import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Every `compareValues` call asks for the type's layout descriptor, as a write to an `Attribute(value:)` input does. Native
/// `TypeDescriptorCache::fetch` (`0x1b1a62c90`) keys its entries by the type and the low byte of the options, that is the comparison
/// mode (`orr x1, x21, x20` with `w21 = options & 0xff`), and the Swift `compareValues(_:_:options:)` and `compareValues(_:_:mode:)`
/// both add the copy-on-write bit before calling `_AGCompareValues` (`orr w3, w8, #0x100` at `0x1b1a79230`; LLDB: options 3 arrive as
/// `0x103`, `mode: .equatableAlways` as `0x103`, `mode: .equatableUnlessPOD` as `0x102`). So, in mode 3, `options: 3`, `options: 0x103`,
/// `mode: .equatableAlways`, the default mode and an input write share one entry: the first of them in the process misses and compares
/// bytes, and every later one uses `==`. Another mode is another entry, and warms nothing in mode 3.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release, 5 of 5 fresh processes, 100 ms between steps) in
/// `tools/GraphContinuationProbe/Results/LayoutCacheKey-2026-12-03` (`out2/`, cells `dbl cv3,cv3`, `dbl cv3,w3`, `dbl cm3,cm3`,
/// `dbl cm3,w3`, `dbl w3,cv103,cv3,cm3`, `arr cv102,w3`, `arr cv100,w3`; `probe-existing/` for the default mode). The engine publishes a
/// descriptor right after the miss, so its second call stands for native's call after the background queue ran. Each test uses a type
/// of its own, so it is cold whatever ran before in the process.
@Suite struct CompareValuesLayoutTests {
    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call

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

    private static let mode3 = ComparisonOptions(rawValue: 0x003)

    private struct WithoutCopyOnWrite: Equatable { var d: Double }
    @Test func compareValuesWithoutTheCopyOnWriteBitIsColdOnceThenUsesEquals() {  // dbl cv3,cv3: ne, eq
        #expect(!compareValues(WithoutCopyOnWrite(d: 0.0), WithoutCopyOnWrite(d: -0.0), options: Self.mode3))
        #expect(compareValues(WithoutCopyOnWrite(d: 0.0), WithoutCopyOnWrite(d: -0.0), options: Self.mode3))
    }

    private struct WithoutCopyOnWriteThenWrite: Equatable { var d: Double }
    @Test func compareValuesWithoutTheCopyOnWriteBitWarmsAnInputWrite() {  // dbl cv3,w3: ne, then w3 ec=0
        #expect(!compareValues(WithoutCopyOnWriteThenWrite(d: 0.0), WithoutCopyOnWriteThenWrite(d: -0.0), options: Self.mode3))
        let (graph, a) = input(WithoutCopyOnWriteThenWrite(d: 0.0))
        #expect(!changes(graph, a, WithoutCopyOnWriteThenWrite(d: -0.0)))
    }

    private struct WriteThenWithoutCopyOnWrite: Equatable { var d: Double }
    @Test func anInputWriteWarmsCompareValuesWithoutTheCopyOnWriteBit() {  // dbl w3,cv103,cv3,cm3: w3 ec=1, then eq
        let (graph, a) = input(WriteThenWithoutCopyOnWrite(d: 0.0))
        #expect(changes(graph, a, WriteThenWithoutCopyOnWrite(d: -0.0)))
        #expect(compareValues(WriteThenWithoutCopyOnWrite(d: 0.0), WriteThenWithoutCopyOnWrite(d: -0.0), options: Self.mode3))
    }

    private struct ByMode: Equatable { var d: Double }
    @Test func compareValuesByModeIsColdOnceThenUsesEquals() {  // dbl cm3,cm3: ne, eq
        #expect(!compareValues(ByMode(d: 0.0), ByMode(d: -0.0), mode: .equatableAlways))
        #expect(compareValues(ByMode(d: 0.0), ByMode(d: -0.0), mode: .equatableAlways))
    }

    private struct ByModeThenWrite: Equatable { var d: Double }
    @Test func compareValuesByModeWarmsAnInputWrite() {  // dbl cm3,w3: ne, then w3 ec=0
        #expect(!compareValues(ByModeThenWrite(d: 0.0), ByModeThenWrite(d: -0.0), mode: .equatableAlways))
        let (graph, a) = input(ByModeThenWrite(d: 0.0))
        #expect(!changes(graph, a, ByModeThenWrite(d: -0.0)))
    }

    private struct ByDefaultMode: Equatable {
        var a: Int64
        var b: Int64
        static func == (l: Self, r: Self) -> Bool { l.a == r.a }
    }
    @Test func theDefaultModeIsColdOnceThenUsesEquals() {  // probe-existing `default`: false, true
        #expect(!compareValues(ByDefaultMode(a: 1, b: 2), ByDefaultMode(a: 1, b: 3)))
        #expect(compareValues(ByDefaultMode(a: 1, b: 2), ByDefaultMode(a: 1, b: 3)))
    }

    /// Guards for the key: another mode is another cache entry. They pass today, because the engine asks its cache only in mode 3;
    /// they keep a cache keyed by the type alone from warming mode 3 when other modes ask it too.
    private struct Mode2ThenWrite: Equatable { var a: [Int] }
    @Test func compareValuesInMode2DoesNotWarmAnInputWrite() {  // arr cv102,w3: w3 ec=1
        _ = compareValues(Mode2ThenWrite(a: Self.fresh(2)), Mode2ThenWrite(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x102))
        let (graph, a) = input(Mode2ThenWrite(a: Self.fresh(2)))
        #expect(changes(graph, a, Mode2ThenWrite(a: Self.fresh(2))))
    }

    private struct BitwiseThenWrite: Equatable { var a: [Int] }
    @Test func compareValuesBitwiseDoesNotWarmAnInputWrite() {  // arr cv100,w3: ne, then w3 ec=1
        #expect(!compareValues(BitwiseThenWrite(a: Self.fresh(2)), BitwiseThenWrite(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x100)))
        let (graph, a) = input(BitwiseThenWrite(a: Self.fresh(2)))
        #expect(changes(graph, a, BitwiseThenWrite(a: Self.fresh(2))))
    }
}
