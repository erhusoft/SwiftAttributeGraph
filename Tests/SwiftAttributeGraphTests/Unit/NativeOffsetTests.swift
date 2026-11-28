import Testing
@testable import SwiftAttributeGraph

/// Where native AttributeGraph 15.8.3 puts the node of an attribute in its table of pages (`ver35`, `ver36`): the page number times 512 plus
/// the position in the page, the first node of a graph being at 512 + 24 = 536. A subgraph takes pages as it grows and gives all of them back
/// when it is freed; the lowest page that was given back is taken first.
@Suite struct NativeOffsetTests {
    struct V24 { var a = 0, b = 0, c = 0 }

    private func inputs(_ graph: Graph, _ sg: Subgraph, _ n: Int) -> [UInt32] {
        (0..<n).map { i in graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: i) }.erased) }
    }

    @Test func theFirstNodesOfFreshSubgraphsTakeConsecutivePages() {
        let graph = Graph()
        let ids = (0..<4).map { _ in inputs(graph, graph.makeSubgraph(), 1)[0] }
        #expect(ids == [536, 1048, 1560, 2072])
    }

    @Test func aSubgraphWithMoreThanTwelveInputsTakesASecondPage() {
        let graph = Graph()
        let ids = inputs(graph, graph.makeSubgraph(), 13)
        #expect(ids == [536, 576, 616, 656, 696, 736, 776, 816, 856, 896, 936, 976, 1048])
    }

    @Test(arguments: [[0, 1, 2, 3], [3, 2, 1, 0], [1, 3, 0, 2], [2, 0, 3, 1]])
    func freedPagesAreTakenAgainLowestFirstWhateverTheOrderTheyWereFreedIn(order: [Int]) {
        let graph = Graph()
        for count in [1, 12, 13] {
            let g = Graph()
            let first = (0..<4).map { _ in g.makeSubgraph() }
            let before = first.map { inputs(g, $0, count) }
            for i in order { first[i].invalidate() }
            let after = (0..<4).map { _ in inputs(g, g.makeSubgraph(), count) }
            #expect(after == before)
        }
        _ = graph
    }

    @Test func aSubgraphThatIsFreedGivesItsPagesToTheNextOneAndALiveOneKeepsItsOwn() {
        let graph = Graph()
        let first = graph.makeSubgraph()
        let before = inputs(graph, first, 13)
        first.invalidate()
        let second = inputs(graph, graph.makeSubgraph(), 13)
        #expect(second == before)
        let third = inputs(graph, graph.makeSubgraph(), 1)
        #expect(third == [1560])
    }

    @Test func creatingEmptySubgraphsChildrenOrUpdatingDoesNotTakeThePage() {
        for step in 0..<4 {
            let graph = Graph()
            let s1 = graph.makeSubgraph()
            _ = inputs(graph, s1, 1)
            s1.invalidate()
            switch step {
            case 0: _ = graph.makeSubgraph()
            case 1: _ = graph.makeSubgraph(parent: graph.makeSubgraph())
            case 2: graph.update(graph.makeSubgraph(), flags: .all)
            default: _ = Graph()
            }
            #expect(inputs(graph, graph.makeSubgraph(), 1) == [536], "step \(step)")
        }
    }

    @Test func aGrowingSubgraphTakesTheFreedPageForItsSecondPage() {
        let graph = Graph()
        let live = graph.makeSubgraph()
        #expect(inputs(graph, live, 1) == [536])
        let s1 = graph.makeSubgraph()
        #expect(inputs(graph, s1, 1) == [1048])
        s1.invalidate()
        let more = inputs(graph, live, 100)
        #expect(more[0] == 576)
        #expect(more[11] == 1048)
    }

    @Test func aFreePageIsGivenToTheFirstSubgraphThatNeedsOne() {
        let graph = Graph()
        let a = graph.makeSubgraph(), b = graph.makeSubgraph()
        #expect(inputs(graph, a, 1) == [536]); #expect(inputs(graph, b, 1) == [1048])
        a.invalidate()
        #expect(inputs(graph, graph.makeSubgraph(), 1) == [536])
        let g2 = Graph()
        let c = g2.makeSubgraph(), d = g2.makeSubgraph()
        #expect(inputs(g2, c, 1) == [536]); #expect(inputs(g2, d, 1) == [1048])
        d.invalidate()
        #expect(inputs(g2, g2.makeSubgraph(), 1) == [1048])
    }

    @Test func theNodesOfAReusedPageSitWhereTheyWouldInAFreshOne() {
        func place(_ order: [String]) -> [UInt32] {
            let graph = Graph()
            let old = graph.makeSubgraph()
            _ = inputs(graph, old, 3)
            old.invalidate()
            let sg = graph.makeSubgraph()
            return order.map { kind in
                switch kind {
                case "int": return graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: 1) }.erased)
                case "v24": return graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: V24()) }.erased)
                default: return graph.nativeOffset(of: graph.withCurrent(sg) { graph.makeRule { 1 } }.erased)
                }
            }
        }
        #expect(place(["int", "v24", "rule"]) == [536, 576, 632])
        #expect(place(["rule", "v24", "int"]) == [536, 584, 640])
    }

    @Test func aPageThatBelongedToTheSubgraphThatWasFreedGoesToTheNextOneNotToTheOther() {
        let graph = Graph()
        let a = graph.makeSubgraph(), b = graph.makeSubgraph()
        _ = inputs(graph, a, 1); _ = inputs(graph, b, 1)
        b.invalidate()
        #expect(inputs(graph, graph.makeSubgraph(), 1) == [1048])
    }
}
