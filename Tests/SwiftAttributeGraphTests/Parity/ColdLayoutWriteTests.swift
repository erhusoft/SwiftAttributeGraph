import Foundation
import Testing
@testable import SwiftAttributeGraph

/// A write to an input created with `Attribute(value:)` (comparison mode 3) while the type's layout descriptor is cold. Native
/// `value_set_internal` (`0x1b1a54bb4`) asks `LayoutDescriptor::fetch` for the descriptor of the value type; the first request of
/// a type in the process misses: `TypeDescriptorCache::fetch` (`0x1b1a62c90`) records the type as pending, queues its construction
/// on a background queue (`drain_queue`, `0x1b1a64164`) and returns no descriptor, so `LayoutDescriptor::compare` (`0x1b1a60dfc`)
/// compares the bytes. Once the descriptor is published, mode 3 compares with `==`. With `AG_ASYNC_LAYOUTS=0` the descriptor is
/// built synchronously and no write is cold.
///
/// Native lines measured on macOS 15.8.3 with the `values-inv` probe (Debug and Release, fresh processes): the first write of a type
/// compares bytes in every process; a write made after the queue ran (100 ms later) uses `==`. Writes in between depend on when the
/// background queue runs; the engine publishes the descriptor right after the miss, the earliest native can, and keeps only the
/// miss. Each test uses a type of its own, so it is cold whatever ran before in the process.
@Suite struct ColdLayoutWriteTests {
    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call
    static let nanA = Double(bitPattern: 0x7ff8_0000_0000_0001)
    static let nanB = Double(bitPattern: 0x7ff8_0000_0000_0002)

    /// Writes `value` and reports whether the input's version rose (the write counted as a change).
    private func changes<V>(_ graph: Graph, _ input: Attribute<V>, _ value: V) -> Bool {
        let before = graph.version(of: input.id)
        graph.setValue(value, for: input)
        return graph.version(of: input.id) != before
    }

    private func input<V>(_ value: V) -> (Graph, Attribute<V>) {
        let graph = Graph()
        let subgraph = graph.makeSubgraph()
        return (graph, graph.withCurrent(subgraph) { Attribute(value: value) })
    }

    private struct PositiveToNegativeZero: Equatable { var d: Double }
    @Test func theFirstWriteOfASignedZeroComparesBytes() {  // wdpos: w1=1, after the queue w3=0
        let (graph, a) = input(PositiveToNegativeZero(d: 0.0))
        #expect(changes(graph, a, PositiveToNegativeZero(d: -0.0)))
        #expect(graph.value(of: a).d.bitPattern == (-0.0 as Double).bitPattern)
        #expect(!changes(graph, a, PositiveToNegativeZero(d: 0.0)))
        #expect(graph.value(of: a).d.bitPattern == (-0.0 as Double).bitPattern)
    }

    private struct NegativeToPositiveZero: Equatable { var d: Double }
    @Test func theFirstWriteOfAPositiveZeroOverANegativeOneComparesBytes() {  // wdneg: w1=1, w3=0
        let (graph, a) = input(NegativeToPositiveZero(d: -0.0))
        #expect(changes(graph, a, NegativeToPositiveZero(d: 0.0)))
        #expect(!changes(graph, a, NegativeToPositiveZero(d: -0.0)))
    }

    private struct SameBitsNaN: Equatable { var d: Double }
    @Test func theFirstWriteOfTheSameNaNBitsIsEqual() {  // wnansame: w1=0, w3=1
        let (graph, a) = input(SameBitsNaN(d: Self.nanA))
        #expect(!changes(graph, a, SameBitsNaN(d: Self.nanA)))
        #expect(changes(graph, a, SameBitsNaN(d: Self.nanA)))
    }

    private struct OtherBitsNaN: Equatable { var d: Double }
    @Test func aNaNWithOtherBitsChangesColdAndWarm() {  // wnandiff: w1=1, w3=1
        let (graph, a) = input(OtherBitsNaN(d: Self.nanA))
        #expect(changes(graph, a, OtherBitsNaN(d: Self.nanB)))
        #expect(changes(graph, a, OtherBitsNaN(d: Self.nanA)))
    }

    private struct RebuiltArray: Equatable { var a: [Int] }
    @Test func theFirstWriteOfARebuiltArrayComparesItsBuffer() {  // warr: w1=1, w3=0
        let (graph, a) = input(RebuiltArray(a: Self.fresh(2)))
        #expect(changes(graph, a, RebuiltArray(a: Self.fresh(2))))
        #expect(!changes(graph, a, RebuiltArray(a: Self.fresh(2))))
    }

    private struct PrewarmedByCompareValues: Equatable { var d: Double }
    @Test func compareValuesWithMode3WarmsTheSameDescriptor() {  // wdpos prewarmcmp: w1=0
        // `AGCompareValues` with options `0x103` fetches the same cache entry (key: the type and the low byte of the options).
        _ = compareValues(PrewarmedByCompareValues(d: 1), PrewarmedByCompareValues(d: 1), options: ComparisonOptions(rawValue: 0x103))
        let (graph, a) = input(PrewarmedByCompareValues(d: 0.0))
        #expect(!changes(graph, a, PrewarmedByCompareValues(d: -0.0)))
    }

    private struct SharedByTwoGraphs: Equatable { var d: Double }
    @Test func theDescriptorIsSharedByEveryGraphInTheProcess() {
        let (first, a) = input(SharedByTwoGraphs(d: 0.0))
        #expect(changes(first, a, SharedByTwoGraphs(d: -0.0)))
        let (second, b) = input(SharedByTwoGraphs(d: 0.0))
        #expect(!changes(second, b, SharedByTwoGraphs(d: -0.0)))
    }

    /// The VALUES fuzzer's own types in a fresh process, where nothing has fetched their descriptors yet.
    @Test func theFuzzerValueTypesAreColdOnTheirFirstWriteInAProcess() async {  // dpos, nansame, arr: w1 = 1, 0, 1
        await #expect(processExitsWith: .success) {
            let graph = Graph()
            let subgraph = graph.makeSubgraph()
            let (double, nan, array) = graph.withCurrent(subgraph) {
                (Attribute(value: 0.0), Attribute(value: [ColdLayoutWriteTests.nanA]), Attribute(value: ColdLayoutWriteTests.fresh(2)))
            }
            var v = graph.version(of: double.id)
            graph.setValue(-0.0, for: double)
            precondition(graph.version(of: double.id) != v, "the first Double write compares bytes")
            v = graph.version(of: double.id)
            graph.setValue(0.0, for: double)
            precondition(graph.version(of: double.id) == v, "a later Double write uses ==")
            v = graph.version(of: array.id)
            graph.setValue(ColdLayoutWriteTests.fresh(2), for: array)
            precondition(graph.version(of: array.id) != v, "the first [Int] write compares the buffer")
            v = graph.version(of: array.id)
            graph.setValue(ColdLayoutWriteTests.fresh(2), for: array)
            precondition(graph.version(of: array.id) == v, "a later [Int] write uses ==")
            _ = nan
        }
    }

    /// `AG_ASYNC_LAYOUTS=0` builds descriptors synchronously (`TypeDescriptorCache::fetch`, `$_0`, read once per process).
    @Test func synchronousLayoutsHaveNoColdWrite() async {  // dpos with AG_ASYNC_LAYOUTS=0: w1=0
        await #expect(processExitsWith: .success) {
            setenv("AG_ASYNC_LAYOUTS", "0", 1)
            let graph = Graph()
            let subgraph = graph.makeSubgraph()
            let double = graph.withCurrent(subgraph) { Attribute(value: 0.0) }
            let v = graph.version(of: double.id)
            graph.setValue(-0.0, for: double)
            precondition(graph.version(of: double.id) == v, "a synchronous descriptor compares with ==")
        }
    }
}
