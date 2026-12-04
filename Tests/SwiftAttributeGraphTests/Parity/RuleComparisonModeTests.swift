import Foundation
import Testing
@testable import SwiftAttributeGraph

/// The comparison mode a rule declares (`_AttributeBody.comparisonMode`) decides how its output is compared. Native puts it in the
/// attribute type's flags, and `_AGGraphSetOutputValue` (`0x1b1a6e26c`) compares each new output with options `0x80000100 | flags & 3`:
/// in mode 3 it asks the layout cache for the entry (type, 3) that inputs and `compareValues` share, so the first comparison of the type
/// in the process is by bytes and later ones use `==`; modes 0 and 1 compare the types here by bytes (mode 1 compares what an existential
/// or an `indirect` case holds: `FieldLayoutComparisonTests`).
///
/// Native lines measured on macOS 15.8.3 (Debug and Release, 5 of 5 fresh processes, 100 ms between steps) in
/// `tools/GraphContinuationProbe/Results/LayoutCacheKey-2026-12-03/out4` (cells `dbl n3,r3,r3`, `dbl n3,r3,w3`, `dbl w3,n3,r3`,
/// `dbl n3,r3,cv103`, `dbl ns3,rs3,rs3`, `arr n0,r0,r0`, `arr n1,r1,r1`, `dbl n2,r2,r2`). The engine publishes a layout right after the
/// miss, so its second comparison stands for native's after the background queue ran. Each test uses a type of its own.
@Suite struct RuleComparisonModeTests {
    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call

    final class Counter { var runs = 0 }

    /// Reads `source` and counts its runs: it runs again only when `source` changed.
    struct Observer<V>: Rule {
        var source: Attribute<V>
        let counter: Counter
        var value: V { counter.runs += 1; return source.value }
    }

    struct Producer3<V>: Rule {
        var trigger: Attribute<Int>
        let make: (Int) -> V
        var value: V { make(trigger.value) }
        static var comparisonMode: ComparisonMode { .equatableAlways }
    }

    struct StatefulProducer3<V>: StatefulRule {
        typealias Value = V
        static var initialValue: V? { nil }
        var trigger: Attribute<Int>
        let make: (Int) -> V
        mutating func updateValue() { value = make(trigger.value) }
        static var comparisonMode: ComparisonMode { .equatableAlways }
    }

    struct Producer0<V>: Rule {
        var trigger: Attribute<Int>
        let make: (Int) -> V
        var value: V { make(trigger.value) }
        static var comparisonMode: ComparisonMode { .bitwise }
    }

    struct Producer1<V>: Rule {
        var trigger: Attribute<Int>
        let make: (Int) -> V
        var value: V { make(trigger.value) }
        static var comparisonMode: ComparisonMode { .indirect }
    }

    struct Producer2<V>: Rule {
        var trigger: Attribute<Int>
        let make: (Int) -> V
        var value: V { make(trigger.value) }
    }

    /// A graph with an `Int` trigger, a producer made by `produce` from it, and an observer of the producer, read once.
    final class Fixture<V> {
        let graph: Graph
        let subgraph: Subgraph
        let trigger: Attribute<Int>
        let observer: Attribute<V>
        let counter: Counter
        var next = 1

        init(_ produce: (Attribute<Int>) -> Attribute<V>) {
            let graph = Graph(), counter = Counter()
            let subgraph = graph.makeSubgraph()
            let trigger = graph.withCurrent(subgraph) { Attribute(value: 0) }
            let observer = graph.withCurrent(subgraph) { Attribute(Observer(source: produce(trigger), counter: counter)) }
            self.graph = graph
            self.counter = counter
            self.subgraph = subgraph
            self.trigger = trigger
            self.observer = observer
            _ = graph.value(of: observer)
        }

        /// Makes the producer produce again, and reports whether its output counted as a change and the value the observer holds.
        func step() -> (changed: Bool, value: V) {
            let before = counter.runs
            graph.setValue(next, for: trigger)
            next += 1
            let value = graph.value(of: observer)
            return (counter.runs != before, value)
        }

        func input(_ value: V) -> Attribute<V> { graph.withCurrent(subgraph) { Attribute(value: value) } }

        func changes(_ input: Attribute<V>, _ value: V) -> Bool {
            let before = graph.version(of: input.id)
            graph.setValue(value, for: input)
            return graph.version(of: input.id) != before
        }
    }

    static func signed(_ i: Int) -> Double { i % 2 == 0 ? 0.0 : -0.0 }
    static func isNegative(_ d: Double) -> Bool { d.sign == .minus }

    private struct ColdThenEquals: Equatable { var d: Double }
    @Test func aRuleInModeThreeComparesBytesOnceThenWithEquals() {  // dbl n3,r3,r3: ec=1/-, ec=0/-
        let f = Fixture { Attribute(Producer3(trigger: $0, make: { ColdThenEquals(d: RuleComparisonModeTests.signed($0)) })) }
        let first = f.step()
        #expect(first.changed && Self.isNegative(first.value.d))
        let second = f.step()
        #expect(!second.changed)
        #expect(Self.isNegative(second.value.d))
    }

    private struct RuleWarmsInput: Equatable { var d: Double }
    @Test func aRuleInModeThreeWarmsAnInputWrite() {  // dbl n3,r3,w3: ec=1/-, then w3 ec=0
        let f = Fixture { Attribute(Producer3(trigger: $0, make: { RuleWarmsInput(d: RuleComparisonModeTests.signed($0)) })) }
        #expect(f.step().changed)
        let a = f.input(RuleWarmsInput(d: 0.0))
        #expect(!f.changes(a, RuleWarmsInput(d: -0.0)))
    }

    private struct InputWarmsRule: Equatable { var d: Double }
    @Test func anInputWriteWarmsARuleInModeThree() {  // dbl w3,n3,r3: w3 ec=1, then r3 ec=0/+
        let warmer = Graph()
        let a = warmer.withCurrent(warmer.makeSubgraph()) { Attribute(value: InputWarmsRule(d: 0.0)) }
        warmer.setValue(InputWarmsRule(d: -0.0), for: a)
        let f = Fixture { Attribute(Producer3(trigger: $0, make: { InputWarmsRule(d: RuleComparisonModeTests.signed($0)) })) }
        let step = f.step()
        #expect(!step.changed)
        #expect(!Self.isNegative(step.value.d))
    }

    private struct RuleWarmsCompareValues: Equatable { var d: Double }
    @Test func aRuleInModeThreeWarmsCompareValues() {  // dbl n3,r3,cv103: eq
        let f = Fixture { Attribute(Producer3(trigger: $0, make: { RuleWarmsCompareValues(d: RuleComparisonModeTests.signed($0)) })) }
        _ = f.step()
        #expect(compareValues(RuleWarmsCompareValues(d: 0.0), RuleWarmsCompareValues(d: -0.0), options: ComparisonOptions(rawValue: 0x103)))
    }

    private struct StatefulColdThenEquals: Equatable { var d: Double }
    @Test func aStatefulRuleInModeThreeComparesBytesOnceThenWithEquals() {  // dbl ns3,rs3,rs3: ec=1/-, ec=0/-
        let f = Fixture { Attribute(StatefulProducer3(trigger: $0, make: { StatefulColdThenEquals(d: RuleComparisonModeTests.signed($0)) })) }
        #expect(f.step().changed)
        let second = f.step()
        #expect(!second.changed)
        #expect(Self.isNegative(second.value.d))
    }

    private struct BitwiseArray: Equatable { var a: [Int] }
    @Test func aRuleInBitwiseModeComparesBytes() {  // arr n0,r0,r0: ec=1, ec=1
        let f = Fixture { Attribute(Producer0(trigger: $0, make: { _ in BitwiseArray(a: RuleComparisonModeTests.fresh(2)) })) }
        #expect(f.step().changed)
        #expect(f.step().changed)
    }

    private struct IndirectArray: Equatable { var a: [Int] }
    @Test func aRuleInIndirectModeComparesBytes() {  // arr n1,r1,r1: ec=1, ec=1
        let f = Fixture { Attribute(Producer1(trigger: $0, make: { _ in IndirectArray(a: RuleComparisonModeTests.fresh(2)) })) }
        #expect(f.step().changed)
        #expect(f.step().changed)
    }

    /// Guard: a rule that keeps the default mode (2) compares a POD by its bytes, as before.
    private struct DefaultModeDouble: Equatable { var d: Double }
    @Test func aRuleWithTheDefaultModeComparesAPODByBytes() {  // dbl n2,r2,r2: ec=1/-, ec=1/+
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { DefaultModeDouble(d: RuleComparisonModeTests.signed($0)) })) }
        #expect(f.step().changed)
        let second = f.step()
        #expect(second.changed && !Self.isNegative(second.value.d))
    }
}
