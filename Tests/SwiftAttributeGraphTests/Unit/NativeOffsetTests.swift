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

    // MARK: the end of a page (ver37)

    struct B1 { var a: UInt8 = 0 }
    struct B2 { var a: UInt16 = 0 }
    struct B4 { var a: UInt32 = 0 }
    struct B12 { var a: UInt32 = 0, b: UInt32 = 0, c: UInt32 = 0 }
    struct B16a8 { var a = 0, b = 0 }
    struct B16a16 { var v = SIMD2<Double>(0, 0) }

    private func offsets<T>(_ make: () -> T, count: Int = 30) -> (ids: [UInt32], next: UInt32) {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let ids = (0..<count).map { _ in graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: make()) }.erased) }
        return (ids, inputs(graph, graph.makeSubgraph(), 1)[0])
    }

    @Test func theEightByteValueOfTheThirteenthIntGoesToTheEndOfTheFirstPage() {
        let r = offsets { 0 }
        #expect(r.ids == [536, 576, 616, 656, 696, 736, 776, 816, 856, 896, 936, 976, 1048, 1076, 1112, 1152, 1192, 1232, 1272, 1312, 1352, 1392,
                          1432, 1472, 1560, 1600, 1640, 1680, 1720, 1760])
        #expect(r.next == 2072)
    }

    @Test func aSmallerOrBiggerSizeClassDoesNotTakeTheEndOfAPage() {
        let one = offsets { B1() }
        #expect(one.ids.prefix(17) == [536, 568, 600, 632, 664, 696, 728, 760, 792, 824, 856, 888, 920, 952, 984, 1048, 1080])
        #expect(one.next == 1560)
        #expect(offsets { B2() }.ids == one.ids)
        #expect(offsets { B4() }.ids == one.ids)
        let twelve = offsets { B12() }
        #expect(twelve.ids.prefix(15) == [536, 576, 616, 656, 696, 736, 776, 816, 856, 896, 936, 976, 1048, 1088, 1128])
        #expect(twelve.next == 2072)
    }

    @Test func sixteenByteValuesLeaveTheirPagesWithoutReusingTheEnd() {
        let a8 = offsets { B16a8() }
        #expect(a8.ids.prefix(12) == [536, 584, 632, 680, 728, 776, 824, 872, 920, 968, 1048, 1096])
        #expect(a8.next == 2072)
        let a16 = offsets { B16a16() }
        #expect(a16.ids.prefix(12) == [536, 592, 640, 688, 736, 784, 832, 880, 928, 976, 1048, 1104])
        #expect(a16.next == 2072)
    }

    @Test func theObserversOfASubgraphTakeTwentyFourBytesOfItsFirstPage() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        _ = sg.addObserver {}
        #expect(inputs(graph, sg, 3) == [560, 600, 640])
        let other = graph.makeSubgraph()
        _ = other.addObserver {}
        _ = other.addObserver {}
        #expect(inputs(graph, other, 1) == [1072])
    }

    @Test func aSubgraphThatAlreadyHasObserversTakesAFreedPageAsSoonAsItIsCreated() {
        let graph = Graph()
        let a = graph.makeSubgraph(); _ = a.addObserver {}
        let b = graph.makeSubgraph(); _ = b.addObserver {}
        a.invalidate()
        let c = graph.makeSubgraph(); _ = c.addObserver {}
        #expect(inputs(graph, c, 1) == [560])
        _ = b
    }
}

/// `ver42` (Bloque 3, G.1) on native 15.8.3: the first `cachedValue` of a subgraph takes 320 bytes of its page for the structure of the cache, besides the node
/// of the entry; the next keys take only their nodes.
@Suite struct CachePageSpaceTests {
    struct Keyed: Rule, Hashable {
        let key: Int
        var value: Int { key }
    }

    @Test func theFirstCachedValueOfASubgraphTakesTheCacheStructureOfThePage() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        func input() -> UInt32 { graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: 0) }.erased) }
        #expect(input() == 536)
        _ = graph.withCurrent(sg) { Keyed(key: 1).cachedValue(owner: nil) }
        #expect(input() == 944)
    }

    @Test func eachFurtherKeyTakesOnlyItsOwnNode() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        func input() -> UInt32 { graph.nativeOffset(of: graph.withCurrent(sg) { Attribute(value: 0) }.erased) }
        _ = input()
        _ = graph.withCurrent(sg) { Keyed(key: 1).cachedValue(owner: nil) }
        _ = graph.withCurrent(sg) { Keyed(key: 2).cachedValue(owner: nil) }
        #expect(input() == 992)
    }
}

/// `ver42` (Bloque 3, B.3): `removeObserver` of a subgraph takes the last observer into the freed place (swap with last), so the observers that stay fire in
/// that order when the subgraph is invalidated.
@Suite struct SubgraphObserverRemovalOrderTests {
    private func fired(removing index: Int?) -> [Int] {
        let graph = Graph(); let sg = graph.makeSubgraph()
        var log: [Int] = []
        var ids: [ObserverID] = []
        for n in 1...3 { ids.append(sg.addObserver { log.append(n) }) }
        if let index { sg.removeObserver(ids[index]) }
        sg.invalidate()
        return log
    }

    @Test func withNothingRemovedTheyFireInOrder() { #expect(fired(removing: nil) == [1, 2, 3]) }
    @Test func removingTheFirstMovesTheLastIntoItsPlace() { #expect(fired(removing: 0) == [3, 2]) }
    @Test func removingTheMiddleOrTheLastKeepsTheOthersInOrder() {
        #expect(fired(removing: 1) == [1, 3])
        #expect(fired(removing: 2) == [1, 2])
    }
}
