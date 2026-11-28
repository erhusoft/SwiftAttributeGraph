import Testing
@testable import SwiftAttributeGraph

/// The raw `valueState` of native AttributeGraph 15.8.3 (`ver33`, the same in cold and warm processes and in debug and release): a rule
/// whose type runs on the main thread carries the bits 0x10 and 0x40 next to the documented ones, and a rule that has not run is dirty and pending.
@Suite struct ValueStateRawBitsTests {
    struct PlainRule: Rule {
        let input: Attribute<Int>
        var value: Int { input.value + 1 }
    }
    struct Accumulating: StatefulRule {
        typealias Value = Int
        let input: Attribute<Int>
        mutating func updateValue() { value = (hasValue ? value : 0) + input.value }
    }

    private func raw(_ a: AnyAttribute) -> UInt8 { a.valueState.rawValue }

    @Test func aPlainRuleCarriesTheMainThreadBitsInEveryState() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(value: 1) }
        let rule = graph.withCurrent(sg) { Attribute(PlainRule(input: input)) }
        #expect(raw(rule.erased) == 83)
        _ = graph.value(of: rule)
        #expect(raw(rule.erased) == 88)
        graph.setValue(2, for: input)
        #expect(raw(rule.erased) == 89)
        _ = graph.value(of: rule)
        #expect(raw(rule.erased) == 88)
        graph.setValue(2, for: input)
        #expect(raw(rule.erased) == 88)
    }

    @Test func aStatefulRuleFollowsTheSameBits() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(value: 1) }
        let rule = graph.withCurrent(sg) { Attribute(Accumulating(input: input)) }
        #expect(raw(rule.erased) == 83)
        _ = graph.value(of: rule)
        #expect(raw(rule.erased) == 88)
        graph.setValue(5, for: input)
        #expect(raw(rule.erased) == 89)
    }

    @Test func anInputWithAValueCarriesOnlyTheValueBit() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(value: 1) }
        #expect(raw(input.erased) == 8)
        graph.setValue(2, for: input)
        #expect(raw(input.erased) == 8)
    }

    @Test func anInputMadeWithNoValueKeepsDirtyAndPendingAfterItsFirstWrite() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(type: Int.self) }
        #expect(raw(input.erased) == 3)
        graph.setValue(1, for: input)
        #expect(raw(input.erased) == 11)
        _ = graph.value(of: input)
        #expect(raw(input.erased) == 11)
        graph.setValue(2, for: input)
        #expect(raw(input.erased) == 11)
    }

    @Test func aRuleWhoseOnlyInputHasNoValueStaysDirtyAndPendingAfterTheWrite() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(type: Int.self) }
        let rule = graph.withCurrent(sg) { Attribute(PlainRule(input: input)) }
        #expect(raw(rule.erased) == 83)
        graph.setValue(1, for: input)
        #expect(raw(rule.erased) == 83)
        _ = graph.value(of: rule)
        #expect(raw(rule.erased) == 88)
    }
}
