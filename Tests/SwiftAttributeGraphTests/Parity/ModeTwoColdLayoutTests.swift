import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Mode 2 (`equatableUnlessPOD`, the default of a rule) has its own entry in the native layout cache, keyed by the type and the mode
/// (`TypeDescriptorCache::fetch`, `0x1b1a62c90`). The first request of the entry in the process misses and compares bytes; later ones
/// use the layout (`==` for a non-POD `Equatable` type). A rule's output asks for it in `_AGGraphSetOutputValue` (`0x1b1a6e26c`, options
/// `0x80000100 | 2`) and `compareValues` in mode 2 in `_AGCompareValues` (`0x102`). A POD is compared by its bytes cold and warm, so only a
/// non-POD type shows the miss. Mode 3 is another entry: an input write or a mode-3 rule warms nothing in mode 2.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release, 5 of 5 fresh processes, 100 ms between steps) in
/// `tools/GraphContinuationProbe/Results/LayoutCacheKey-2026-12-03` (`out2/` and `out4/`, cells `arr n2,r2,r2`, `arr ns2,rs2,rs2`,
/// `arr cv102,cv102`, `arr cm2,cm2`, `arr cv102,n2,r2`, `arr n2,r2,cv102`, `arr w3,n2,r2`, `arr n3,r3,cv102`). The engine publishes a
/// layout right after the miss, so its second request stands for native's after the background queue ran. Each test uses a type of its
/// own. The engine's own `makeInput` and `makeRule` with an explicit policy have no native counterpart and stay warm.
@Suite struct ModeTwoColdLayoutTests {
    typealias Fixture = RuleComparisonModeTests.Fixture
    typealias Producer2 = RuleComparisonModeTests.Producer2
    typealias Producer3 = RuleComparisonModeTests.Producer3

    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call

    struct StatefulProducer2<V>: StatefulRule {
        typealias Value = V
        static var initialValue: V? { nil }
        var trigger: Attribute<Int>
        let make: (Int) -> V
        mutating func updateValue() { value = make(trigger.value) }
    }

    private struct DefaultRuleArray: Equatable { var a: [Int] }
    @Test func aDefaultRuleComparesTheFirstOutputOfANonPODTypeByBytes() {  // arr n2,r2,r2: ec=1, ec=0
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { _ in DefaultRuleArray(a: ModeTwoColdLayoutTests.fresh(2)) })) }
        #expect(f.step().changed)
        #expect(!f.step().changed)
    }

    private struct DefaultStatefulArray: Equatable { var a: [Int] }
    @Test func aDefaultStatefulRuleComparesTheFirstOutputOfANonPODTypeByBytes() {  // arr ns2,rs2,rs2: ec=1, ec=0
        let f = Fixture { Attribute(StatefulProducer2(trigger: $0, make: { _ in DefaultStatefulArray(a: ModeTwoColdLayoutTests.fresh(2)) })) }
        #expect(f.step().changed)
        #expect(!f.step().changed)
    }

    private struct CompareOptionsArray: Equatable { var a: [Int] }
    @Test func compareValuesInModeTwoIsColdOnceThenUsesEquals() {  // arr cv102,cv102: ne, eq
        let options = ComparisonOptions(rawValue: 0x102)
        #expect(!compareValues(CompareOptionsArray(a: Self.fresh(2)), CompareOptionsArray(a: Self.fresh(2)), options: options))
        #expect(compareValues(CompareOptionsArray(a: Self.fresh(2)), CompareOptionsArray(a: Self.fresh(2)), options: options))
    }

    private struct CompareModeArray: Equatable { var a: [Int] }
    @Test func compareValuesByModeTwoIsColdOnceThenUsesEquals() {  // arr cm2,cm2: ne, eq
        #expect(!compareValues(CompareModeArray(a: Self.fresh(2)), CompareModeArray(a: Self.fresh(2)), mode: .equatableUnlessPOD))
        #expect(compareValues(CompareModeArray(a: Self.fresh(2)), CompareModeArray(a: Self.fresh(2)), mode: .equatableUnlessPOD))
    }

    private struct CompareWarmsRule: Equatable { var a: [Int] }
    @Test func compareValuesInModeTwoWarmsADefaultRule() {  // arr cv102,n2,r2: ne, then r2 ec=0
        _ = compareValues(CompareWarmsRule(a: Self.fresh(2)), CompareWarmsRule(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x102))
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { _ in CompareWarmsRule(a: ModeTwoColdLayoutTests.fresh(2)) })) }
        #expect(!f.step().changed)
    }

    private struct RuleWarmsCompare: Equatable { var a: [Int] }
    @Test func aDefaultRuleWarmsCompareValuesInModeTwo() {  // arr n2,r2,cv102: r2 ec=1, then eq
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { _ in RuleWarmsCompare(a: ModeTwoColdLayoutTests.fresh(2)) })) }
        #expect(f.step().changed)
        #expect(compareValues(RuleWarmsCompare(a: Self.fresh(2)), RuleWarmsCompare(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x102)))
    }

    /// Mode 3 is another entry of the cache.
    private struct InputThenDefaultRule: Equatable { var a: [Int] }
    @Test func anInputWriteDoesNotWarmADefaultRule() {  // arr w3,n2,r2: w3 ec=1, then r2 ec=1
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { _ in InputThenDefaultRule(a: ModeTwoColdLayoutTests.fresh(2)) })) }
        let a = f.input(InputThenDefaultRule(a: Self.fresh(2)))
        #expect(f.changes(a, InputThenDefaultRule(a: Self.fresh(2))))
        #expect(f.step().changed)
    }

    /// With no observer: the observer of ``RuleComparisonModeTests/Fixture`` is a rule in mode 2 of the same type, and comparing its
    /// own output warms the entry (type, 2), in native as here. The last line shows the rule compared in mode 3.
    private struct ModeThreeThenCompare: Equatable { var a: [Int] }
    @Test func aRuleInModeThreeDoesNotWarmCompareValuesInModeTwo() {  // arr n3,r3,cv102: r3 ec=1, then ne
        let graph = Graph()
        let subgraph = graph.makeSubgraph()
        let trigger = graph.withCurrent(subgraph) { Attribute(value: 0) }
        let producer = graph.withCurrent(subgraph) {
            Attribute(Producer3(trigger: trigger, make: { _ in ModeThreeThenCompare(a: ModeTwoColdLayoutTests.fresh(2)) }))
        }
        _ = graph.value(of: producer)
        graph.setValue(1, for: trigger)
        _ = graph.value(of: producer)
        #expect(!compareValues(ModeThreeThenCompare(a: Self.fresh(2)), ModeThreeThenCompare(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x102)))
        #expect(compareValues(ModeThreeThenCompare(a: Self.fresh(2)), ModeThreeThenCompare(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x103)))
    }

    /// Guard: the engine's own `makeInput` with the mode-2 policy has no native counterpart and stays warm.
    private struct EngineInputArray: Equatable { var a: [Int] }
    @Test func theEnginesOwnModeTwoInputStaysWarm() {
        let graph = Graph()
        let input = graph.makeInput(EngineInputArray(a: Self.fresh(2)), comparison: .comparison(.equatableUnlessPOD))
        let before = graph.version(of: input.id)
        graph.setValue(EngineInputArray(a: Self.fresh(2)), for: input)
        #expect(graph.version(of: input.id) == before)
    }
}
