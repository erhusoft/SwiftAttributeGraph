import Foundation
import Testing
@testable import SwiftAttributeGraph

/// `Attribute.value { nonmutating set }` and `Attribute.wrappedValue { nonmutating set }`.
///
/// Native 15.8.3 exports both (`$s14AttributeGraph0A0V5valuexvs` at `0x1b1a75640`, the `wrappedValue` setter at `0x1b1a75aec`); they and
/// `setValue(_:)` (`0x1b1a75658`) end in the same closure, which calls `AGGraphSetValue`. The setters drop its `Bool` and consume their
/// argument. Measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes): the three give the same values and the same stops
/// in every case of `tools/GraphContinuationProbe/Results/AttributeValueSetter-2026-12-03` and `…/WriteParity-2026-12-03`.
@Suite struct AttributeSetterTests {
    final class Counter { var runs = 0 }
    struct Reader: Rule { var source: Attribute<Int>; let counter: Counter; var value: Int { counter.runs += 1; return source.value } }
    struct Seven: Rule { let counter: Counter; var value: Int { counter.runs += 1; return 7 } }
    struct Doubler: Rule { var source: Attribute<Int>; var value: Int { source.value * 2 } }

    enum Setter: CaseIterable { case value, wrappedValue }
    static func write(_ attribute: Attribute<Int>, _ newValue: Int, with setter: Setter) {
        switch setter {
        case .value: attribute.value = newValue
        case .wrappedValue: attribute.wrappedValue = newValue
        }
    }

    /// `sInput`: a new value, an equal one, a new one; the reader runs after the changes only: `ec=2,v=2 ec=2,v=2 ec=3,v=3`.
    @Test(arguments: Setter.allCases) func writesAnInput(with setter: Setter) {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let input = sub.apply { Attribute(value: 1) }
        let reader = sub.apply { Attribute(Reader(source: input, counter: counter)) }
        _ = reader.value
        var seen: [String] = []
        for v in [2, 2, 3] {
            Self.write(input, v, with: setter)
            _ = reader.value
            seen.append("ec=\(counter.runs),v=\(input.value)")
        }
        #expect(seen == ["ec=2,v=2", "ec=2,v=2", "ec=3,v=3"])
    }

    /// `sTypeInput`: an input without a value is given one: `v=5,state=11`.
    @Test(arguments: Setter.allCases) func givesAnInputItsFirstValue(with setter: Setter) {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph)
        let input: Attribute<Int> = sub.apply { Attribute(type: Int.self) }
        Self.write(input, 5, with: setter)
        #expect(input.value == 5)
        #expect(input.valueState.rawValue == 11)
    }

    /// `sNonPOD`: a `String` is consumed and stored.
    @Test func writesANonTrivialValue() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph)
        let input = sub.apply { Attribute(value: "a") }
        input.value = "b" + String(repeating: "x", count: 40)
        #expect(input.value.count == 41)
        input.wrappedValue = "c"
        #expect(input.value == "c")
    }

    /// `rNotRunPlain`: a rule that never ran still runs on its next read: `state=91 read=7,runs=1`.
    @Test(arguments: Setter.allCases) func writesARuleThatNeverRan(with setter: Setter) {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        Self.write(rule, 50, with: setter)
        #expect(rule.valueState.rawValue == 91)
        #expect(rule.value == 7)
        #expect(counter.runs == 1)
    }

    /// `rRanNoInputs`: a rule without inputs that ran keeps the written value: `state=88 read=50,runs=1`.
    @Test(arguments: Setter.allCases) func writesARuleWithoutInputsThatRan(with setter: Setter) {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        Self.write(rule, 50, with: setter)
        #expect(rule.valueState.rawValue == 88)
        #expect(rule.value == 50)
        #expect(counter.runs == 1)
    }

    /// `uNoReader`: through `@Attribute` inside a rule body, an input nothing reads is written (`target=101`).
    @Test func writesThroughThePropertyWrapperInsideARule() {
        struct Writes: Rule {
            @Attribute var source: Int
            @Attribute var target: Int
            var value: Int { let s = source; target = 101; return s }
        }
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph)
        let target = sub.apply { Attribute(value: 0) }
        let rule = sub.apply { Attribute(Writes(source: Attribute(value: 1), target: target)) }
        #expect(rule.value == 1)
        #expect(target.value == 101)
    }

    // MARK: - Stops, as with setValue(_:)

    static func writeRuleThatRan(with setter: Setter) {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let source = sub.apply { Attribute(value: 1) }
        let rule = sub.apply { Attribute(Doubler(source: source)) }
        _ = rule.value
        write(rule, 50, with: setter)
        withExtendedLifetime(graph) {}
    }

    /// `rRanWithInputs`: a rule with an input edge and a value.
    @Test func stopsOnARuleWithAnInputThatRan() async {
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeRuleThatRan(with: .value) }
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeRuleThatRan(with: .wrappedValue) }
    }

    static func writeIndirect(with setter: Setter) {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let input = sub.apply { Attribute(value: 1) }
        let indirect = sub.apply { IndirectAttribute(source: input) }
        write(indirect.projectedValue, 9, with: setter)
        withExtendedLifetime(graph) {}
    }

    /// `sIndirect`: the attribute of an `IndirectAttribute` is not a direct identifier.
    @Test func stopsOnAnIndirectAttribute() async {
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeIndirect(with: .value) }
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeIndirect(with: .wrappedValue) }
    }

    static func writeReadInputDuringUpdate(with setter: Setter) {
        struct Writes: Rule {
            var source: Attribute<Int>; let target: Attribute<Int>; let setter: Setter
            var value: Int { let s = source.value; AttributeSetterTests.write(target, 101, with: setter); return s }
        }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let target = sub.apply { Attribute(value: 0) }
        _ = sub.apply { Attribute(Reader(source: target, counter: Counter())) }.value
        _ = sub.apply { Attribute(Writes(source: Attribute(value: 1), target: target, setter: setter)) }.value
        withExtendedLifetime(graph) {}
    }

    /// `uReader`: during an update, an input another rule read.
    @Test func stopsOnAReadInputDuringAnUpdate() async {
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeReadInputDuringUpdate(with: .value) }
        await #expect(processExitsWith: .failure) { AttributeSetterTests.writeReadInputDuringUpdate(with: .wrappedValue) }
    }
}
