import Testing
@testable import SwiftAttributeGraph

/// Native AttributeGraph keeps the edge vectors of a node in the pages of its subgraph, beside the nodes and values that
/// ``NativeOffsetTests`` covers. `AG::Graph::add_input` (15.8.3 `0x1b1a560d0`) grows the reader's input vector in the reader's zone
/// (`vector<InputEdge>::reserve_slow`: 5 bytes an edge, no alignment) and then the source's output vector in the source's zone
/// (`vector<OutputEdge>::reserve_slow`: 4 bytes an edge, aligned to 4); both start at two edges and double. `zone::realloc_bytes`
/// (`0x1b1a49f1c`) grows a vector in place when it ends where its page is in use, and otherwise moves it and gives the old block to the
/// free list, which `zone::alloc_bytes_recycle` (`0x1b1a4a010`) reuses only for a request of exactly its size.
///
/// The cases are the reductions of the `FUZZ_CACHED` residuals 1164, 203892 and 203605 and three cases of the allocator itself, measured
/// natively on macOS 15.8.3 in Debug and Release, one process each (`tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`).
/// Every subgraph has an invalidation observer, as in the fuzzer (24 bytes of its page), and stays alive to the end.
@Suite struct EdgeVectorPageTests {
    final class Counter { var count = 0 }

    /// The rule of the fuzzer's CACHED phase: equal when the key and the input are.
    struct KeyedRule: Rule, Hashable {
        var key: Int
        var inp: Attribute<Int>
        let counter: Counter
        static func == (lhs: KeyedRule, rhs: KeyedRule) -> Bool { lhs.key == rhs.key && lhs.inp == rhs.inp }
        func hash(into hasher: inout Hasher) {
            hasher.combine(key)
            hasher.combine(inp)
        }
        var value: Int {
            counter.count += 1
            return inp.value &+ key
        }
    }

    struct SumRule: Rule {
        var inputs: [Attribute<Int>]
        var value: Int { inputs.reduce(0) { $0 &+ $1.value } }
    }

    final class Scene {
        let graph = Graph()
        let counter = Counter()
        var tokens: [SubgraphObservationToken] = []

        func subgraph() -> Subgraph {
            let s = Subgraph(graph: graph)
            tokens.append(graph.observe(s, onInvalidate: {}))
            return s
        }
        func input(_ value: Int, in s: Subgraph) -> Attribute<Int> { s.apply { Attribute(value: value) } }
        func id<V>(_ attribute: Attribute<V>) -> UInt32 { graph.nativeOffset(of: attribute.erased) }
        func cached(_ key: Int, _ inp: Attribute<Int>, in s: Subgraph) -> Int {
            s.apply { KeyedRule(key: key, inp: inp, counter: counter).cachedValue(options: [], owner: nil) }
        }
        func cachedIfExists(_ key: Int, _ inp: Attribute<Int>, in s: Subgraph) -> Int? {
            s.apply { KeyedRule(key: key, inp: inp, counter: counter).cachedValueIfExists(options: [], owner: nil) }
        }
    }

    @Test func theInputVectorOfACachedNodeThatDoesNotFitStartsASecondPage() {  // edge-page
        let x = Scene()
        let s0 = x.subgraph()
        let a0 = x.input(7, in: s0), a1 = x.input(10, in: s0)
        #expect(x.cached(0, a1, in: s0) == 10)
        let s1 = x.subgraph()
        let a2 = x.input(3, in: s0), a3 = x.input(2, in: s1)
        #expect([a0, a1, a2, a3].map(x.id) == [560, 600, 1072, 1584])
    }

    @Test func aCachedEntryIsNotFoundWithAnInputThatEdgesPushedToAnotherPage() {  // 1164
        let x = Scene()
        let s0 = x.subgraph()
        let a0 = x.input(-1, in: s0)
        let s1 = x.subgraph()
        let a1 = x.input(2, in: s1)
        #expect(x.cached(2, a1, in: s0) == 4)
        s1.invalidate()
        let a2 = x.input(16, in: s0)
        let a7 = x.input(7, in: x.subgraph())
        #expect([a0, a1, a2, a7].map(x.id) == [560, 1072, 1048, 1584])
        #expect(x.cachedIfExists(2, a7, in: s0) == nil)
    }

    @Test func aCachedEntryIsNotFoundWithAnInputOfASubgraphThatEdgesMovedOnePageLater() {  // 203892
        let x = Scene()
        let s0 = x.subgraph()
        let a0 = x.input(7, in: s0), a1 = x.input(10, in: s0)
        #expect(x.cached(0, a1, in: s0) == 10)
        let s1 = x.subgraph()
        let a3 = x.input(2, in: s1)
        let s2 = x.subgraph()
        #expect(x.cached(2, a3, in: s2) == 4)
        s1.invalidate()
        s0.invalidate()
        _ = x.subgraph()
        let a4 = x.input(9, in: x.subgraph())
        #expect([a0, a1, a3, a4].map(x.id) == [560, 600, 1584, 1072])
        #expect(x.cachedIfExists(2, a4, in: s2) == nil)
    }

    @Test func anInputThatEdgesPushedToTheNewestPageIsVisitedFirstByForEach() {  // 203605
        let x = Scene()
        let s0 = x.subgraph()
        let a0 = x.input(5, in: s0)
        let a1 = x.input(5, in: x.subgraph())
        a0.flags = AttributeFlags(rawValue: 9)
        #expect(x.cached(1, a1, in: s0) == 6)
        let a2 = x.input(5, in: s0), a3 = x.input(6, in: s0), a5 = x.input(7, in: s0)
        a3.flags = AttributeFlags(rawValue: 10)
        a5.flags = AttributeFlags(rawValue: 9)
        a2.flags = AttributeFlags(rawValue: 8)
        #expect([a0, a1, a2, a3, a5].map(x.id) == [560, 1072, 1560, 1600, 1640])
        var visited: [AnyAttribute] = []
        s0.forEach(AttributeFlags(rawValue: 9)) { visited.append($0) }
        #expect(visited == [a2.erased, a5.erased, a3.erased, a0.erased])
    }

    @Test func anInputVectorFollowedByOutputVectorsMovesWhenItGrows() {  // edge-growth
        let x = Scene()
        let s0 = x.subgraph()
        let ins = (0..<3).map { x.input($0, in: s0) }
        let r = s0.apply { Attribute(SumRule(inputs: ins)) }
        #expect(r.value == 3)
        let next = x.input(9, in: s0)
        #expect((ins + [r, next]).map(x.id) == [560, 600, 640, 680, 784])
    }

    @Test func anInputVectorAtTheEndOfItsPageGrowsInPlace() {  // edge-inplace
        let x = Scene()
        let s0 = x.subgraph(), s1 = x.subgraph()
        let ins = (0..<3).map { x.input($0, in: s1) }
        let r = s0.apply { Attribute(SumRule(inputs: ins)) }
        #expect(r.value == 3)
        let next0 = x.input(9, in: s0), next1 = x.input(9, in: s1)
        #expect((ins + [r, next0, next1]).map(x.id) == [1072, 1112, 1152, 560, 632, 1216])
    }

    @Test func theBlockAMovedVectorLeftIsReusedOnlyByARequestOfItsSize() {  // edge-recycle
        let x = Scene()
        let s0 = x.subgraph(), s1 = x.subgraph()
        let ins = (0..<3).map { x.input($0, in: s0) }
        let r = s0.apply { Attribute(SumRule(inputs: ins)) }
        #expect(r.value == 3)
        let other = (0..<2).map { x.input($0, in: s1) }
        let r2 = s0.apply { Attribute(SumRule(inputs: other)) }
        #expect(r2.value == 1)
        let next = x.input(9, in: s0)
        #expect((ins + other + [r2, next]).map(x.id) == [560, 600, 640, 1072, 1112, 784, 832])
    }
}
