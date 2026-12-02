import Testing
@testable import SwiftAttributeGraph

/// Native macOS 15.8.3, `continuation-contexts`: handles have distinct contexts and share graph counters.
@Suite struct SharedHandleCounterTests {
    @Test func sharedHandlesHaveDistinctContextIdentifiersAndSharedEvaluationCounters() {
        let primary = Graph()
        let shared = Graph(shared: primary)
        let nested = Graph(shared: shared)
        let scope = shared.makeSubgraph()
        let rule = shared.withCurrent(scope) { Attribute(value: 4) }
        let computed = shared.withCurrent(scope) { shared.makeRule { rule.value + 1 } }
        let handles = [primary, shared, nested]
        #expect(Set(handles.map { $0.counter(for: .contextID) }).count == 3)
        #expect(Set(handles.map { $0.counter(for: .graphID) }).count == 1)
        #expect(computed.value == 5)
        #expect(handles.map { $0.counter(for: .updates) } == [1, 1, 1])
        #expect(handles.map { $0.counter(for: .transactions) } == [1, 1, 1])
        #expect(handles.map { $0.counter(for: .changes) } == [2, 2, 2])
        #expect(handles.map { $0.counter(for: .nodes) } == [2, 2, 2])
    }

    @Test func sharedNeedsUpdateIsDrainedByACleanRuleReadInThePrimaryGraph() {
        let primary = Graph()
        let shared = Graph(shared: primary)
        let scope = shared.makeSubgraph()
        let input = shared.withCurrent(scope) { Attribute(value: 4) }
        let rule = shared.withCurrent(scope) { shared.makeRule { input.value + 1 } }
        #expect(rule.value == 5)
        var notices: [String] = []
        primary.onUpdate { notices.append("primary") }
        shared.onUpdate { notices.append("shared") }
        shared.setNeedsUpdate()
        #expect(primary.counter(for: .needsUpdate) == 1)
        #expect(shared.counter(for: .needsUpdate) == 1)
        #expect(primary.counter(for: .contextNeedsUpdate) == 0)
        #expect(shared.counter(for: .contextNeedsUpdate) == 1)
        #expect(input.value == 4)
        #expect(notices.isEmpty)
        #expect(rule.value == 5)
        #expect(notices == ["shared"])
        #expect(primary.counter(for: .needsUpdate) == 0)
        #expect(shared.counter(for: .contextNeedsUpdate) == 0)
    }

    @Test(arguments: [UInt8(0), 1, 2])
    func aSubgraphUpdateDrainsTheSharedContextBeforeSelectingAttributes(_ flags: UInt8) {
        let primary = Graph()
        let shared = Graph(shared: primary)
        let scope = shared.makeSubgraph()
        let source = shared.withCurrent(scope) { Attribute(value: 4) }
        let rule = shared.withCurrent(scope) { shared.makeRule { source.value + 1 } }
        rule.flags = .init(rawValue: 1)
        var notices = 0
        shared.onUpdate { notices += 1 }
        shared.setNeedsUpdate()
        scope.update(flags: .init(rawValue: flags))
        #expect(notices == 1)
        #expect(primary.counter(for: .needsUpdate) == 0)
        #expect(shared.counter(for: .contextNeedsUpdate) == 0)
    }

    @Test func anOffsetOverAnInputDoesNotCountAsAnUpdateOrATransaction() {
        struct Pair { var x: Int; var y: Int }
        let graph = Graph()
        let scope = graph.makeSubgraph()
        let source = graph.withCurrent(scope) { Attribute(value: Pair(x: 3, y: 8)) }
        let offset = graph.withCurrent(scope) { source.unsafeOffset(at: 0, as: Int.self) }
        #expect(offset.value == 3)
        #expect(graph.counter(for: .updates) == 0)
        #expect(graph.counter(for: .transactions) == 0)
    }

    @Test func anOffsetOverAComputedValueCountsOnlyTheSourceRule() {
        struct Pair { var x: Int; var y: Int }
        let graph = Graph()
        let scope = graph.makeSubgraph()
        let input = graph.withCurrent(scope) { Attribute(value: 4) }
        let source = graph.withCurrent(scope) { graph.makeRule { Pair(x: input.value, y: 8) } }
        let offset = graph.withCurrent(scope) { source.unsafeOffset(at: 0, as: Int.self) }
        #expect(offset.value == 4)
        #expect(graph.counter(for: .updates) == 1)
        #expect(graph.counter(for: .transactions) == 1)
    }

    @Test func resolvingTheCounterSourceOfTwentyThousandOffsetsIsIterative() {
        let graph = Graph()
        let scope = graph.makeSubgraph()
        var offset = graph.withCurrent(scope) { Attribute(value: 3) }
        for _ in 0..<20_000 {
            offset = graph.withCurrent(scope) { offset.unsafeOffset(at: 0, as: Int.self) }
        }
        #expect(!graph.isCountedRule(offset.id.index))
        scope.invalidate()
        #expect(graph.nodeCount == 0)
    }

    @Test func nestedCrossContextEvaluationReportsEveryActiveContextAsUpdating() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let g3 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        var observed: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        let rB = s2.apply {
            g2.makeRule {
                observed = (
                    g1.counter(for: .contextThreadUpdating),
                    g2.counter(for: .contextThreadUpdating),
                    g3.counter(for: .contextThreadUpdating),
                    g1.counter(for: .threadUpdating)
                )
                return 42
            }
        }
        let rA = s1.apply { g1.makeRule { rB.value + 1 } }
        #expect(rA.value == 43)
        withExtendedLifetime((g1, g2, g3, s1, s2)) {
            #expect(observed == (1, 1, 0, 1))
        }
    }

    @Test func creatingAndInvalidatingSharedHandleDoesNotCountSyntheticRootSubgraph() {
        let g1 = Graph()
        #expect(g1.counter(for: .subgraphs) == 0)
        #expect(g1.counter(for: .createdSubgraphs) == 0)

        let g2 = Graph(shared: g1)
        #expect(g1.counter(for: .subgraphs) == 0)
        #expect(g1.counter(for: .createdSubgraphs) == 0)
        #expect(g2.counter(for: .subgraphs) == 0)
        #expect(g2.counter(for: .createdSubgraphs) == 0)

        let s2 = Subgraph(graph: g2)
        #expect(g1.counter(for: .subgraphs) == 1)
        #expect(g1.counter(for: .createdSubgraphs) == 1)
        #expect(g2.counter(for: .subgraphs) == 1)
        #expect(g2.counter(for: .createdSubgraphs) == 1)

        g2.invalidate()
        #expect(g1.counter(for: .subgraphs) == 0)
        #expect(g1.counter(for: .createdSubgraphs) == 1)
        withExtendedLifetime((g1, g2, s2)) {}
    }

    @Test func readingCounterOnInvalidatedSharedHandleStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let g1 = Graph()
            let g2 = Graph(shared: g1)
            g2.invalidate()
            _ = g2.counter(for: .nodes)
            withExtendedLifetime((g1, g2)) {}
        }
    }
}
