import Testing
@testable import SwiftAttributeGraph

/// `Attribute.graph`, `AnyAttribute.graph`, `Subgraph.graph` and `Graph.graph(of:)`: the graph a handle belongs to
/// (`AGGraphGetAttributeGraph` and `AGSubgraphGetGraph` in native AttributeGraph). Native returns the very graph object
/// the attribute or subgraph was created with, also with two graphs in the process; asking a dead handle traps [O].
@Suite struct GraphOfHandleTests {
    @Test func anAttributeKnowsItsGraph() {
        let graph = Graph()
        let input = graph.makeInput(1)
        let rule = graph.makeRule { graph.value(of: input) + 1 }
        #expect(input.graph === graph)
        #expect(rule.graph === graph)
        #expect(input.erased.graph === graph)
        #expect(Graph.graph(of: rule.erased) === graph)
    }

    @Test func twoGraphsInTheSameProcessDoNotMix() {
        let g1 = Graph()
        let g2 = Graph()
        let s1 = g1.makeSubgraph()
        let s1b = g1.makeSubgraph()
        let s2 = g2.makeSubgraph()
        let a1 = g1.withCurrent(s1) { g1.makeInput(1) }
        let a2 = g2.withCurrent(s2) { g2.makeInput(2) }
        let b1 = g1.withCurrent(s1b) { g1.makeInput(3) }
        #expect(a1.id.index == a2.id.index, "the same slot index in two graphs")
        #expect(a1.graph === g1 && a2.graph === g2 && b1.graph === g1)
        #expect(a1.graph !== g2 && a1.graph !== a2.graph)
        #expect(s1.graph === g1 && s1b.graph === g1 && s2.graph === g2 && s1.graph !== g2)
        #expect(g1.rootSubgraph.graph === g1)
        #expect(a1.id != a2.id, "IDs of different graphs differ even in the same slot")
        #expect(s1.id != s2.id)
    }

    @Test func aRecycledSlotStillBelongsToTheSameGraph() {
        let graph = Graph()
        let sub = graph.makeSubgraph()
        let old = graph.withCurrent(sub) { graph.makeInput(1) }
        sub.invalidate()
        let fresh = graph.makeInput(2)
        #expect(fresh.id.index == old.id.index)
        #expect(fresh.graph === graph)
        #expect(Graph.graph(of: old.erased) == nil, "a dead attribute belongs to no graph")
        let again = graph.makeSubgraph()
        #expect(again.graph === graph)
        again.invalidate()
        #expect(Graph.graph(of: again) == nil)
    }

    @Test func aSlotReusedManyTimesKeepsResolvingToItsGraph() {
        let graph = Graph()
        var last = graph.makeInput(0)
        let sub = graph.makeSubgraph()
        var current = sub
        // More cycles than the 16 bits of generation that one slot can use: the slot is retired, never wrapped.
        for i in 0..<70_000 {
            let attribute = graph.withCurrent(current) { graph.makeInput(i) }
            #expect(attribute.graph === graph)
            current.invalidate()
            #expect(Graph.graph(of: attribute.erased) == nil)
            #expect(Graph.graph(of: current) == nil)
            current = graph.makeSubgraph()
            last = attribute
        }
        #expect(Graph.graph(of: last.erased) == nil)
        let survivor = graph.withCurrent(current) { graph.makeInput(1) }
        #expect(survivor.graph === graph)
        #expect(graph.value(of: survivor) == 1)
    }

    @Test func aHandleOfAGraphThatIsGoneBelongsToNothing() {
        var attribute: Attribute<Int>?
        var subgraph: Subgraph?
        do {
            let graph = Graph()
            attribute = graph.makeInput(1)
            subgraph = graph.makeSubgraph()
        }
        let later = Graph()
        _ = later.makeInput(1)
        #expect(Graph.graph(of: attribute!.erased) == nil)
        #expect(Graph.graph(of: subgraph!) == nil)
    }

    @Test func sharedHandlesResolveToTheirOwnPublicGraphHandle() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let g3 = Graph(shared: g1)

        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let s3 = Subgraph(graph: g3)

        let a1 = s1.apply { Attribute(value: 1) }
        let a2 = s2.apply { Attribute(value: 2) }
        let a3 = s3.apply { Attribute(value: 3) }

        #expect(s1.graph === g1)
        #expect(a1.graph === g1)
        #expect(a1.erased.graph === g1)
        #expect(Graph.graph(of: a1.erased) === g1)

        #expect(s2.graph === g2 && s2.graph !== g1)
        #expect(a2.graph === g2 && a2.graph !== g1)
        #expect(Graph.graph(of: s2) === g2)
        #expect(Graph.graph(of: a2.erased) === g2)

        #expect(s3.graph === g3 && s3.graph !== g1 && s3.graph !== g2)
        #expect(a3.graph === g3 && a3.graph !== g1 && a3.graph !== g2)

        // Adding s2 as a child of s1 does not change s2/a2's owning handle.
        s1.addChild(s2)
        #expect(s2.graph === g2)
        #expect(a2.graph === g2)

        // Invalidating g1 keeps g3's independent subgraph/attribute resolving to g3.
        g1.invalidate()
        #expect(s3.graph === g3)
        #expect(a3.graph === g3)
    }

    @Test func sharedHandleIdentitySurvivesPrimaryARCReleaseAndSlotReuse() {
        weak var weakG1: Graph?
        var g2: Graph!
        var s2: Subgraph!
        var a2: Attribute<Int>!
        do {
            let g1 = Graph()
            weakG1 = g1
            g2 = Graph(shared: g1)
            s2 = Subgraph(graph: g2)
            a2 = s2.apply { Attribute(value: 42) }
        }
        #expect(weakG1 == nil)
        #expect(s2.graph === g2)
        #expect(a2.graph === g2)
        #expect(a2.value == 42)

        // Recycle slots on g2 after primary handle release and verify identity still resolves to g2.
        for i in 0..<256 {
            let child = Subgraph(graph: g2)
            let attr = child.apply { Attribute(value: i) }
            #expect(child.graph === g2)
            #expect(attr.graph === g2)
            child.invalidate()
            #expect(Graph.graph(of: attr.erased) == nil)
            #expect(Graph.graph(of: child) == nil)
        }
        #expect(s2.graph === g2)
        #expect(a2.graph === g2)
    }
}
