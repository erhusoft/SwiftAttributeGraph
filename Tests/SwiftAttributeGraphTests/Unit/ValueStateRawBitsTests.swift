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

    struct NoFlags: Rule {
        static var flags: AttributeTypeFlags { [] }
        var value: Int { 1 }
    }
    struct MainAndAsync: Rule {
        static var flags: AttributeTypeFlags { [.mainThread, .asyncThread] }
        var value: Int { 1 }
    }

    @Test func aMapAndAFocusCarryNoMainThreadBitsButAreDirtyAndPendingUntilTheyRun() {
        struct Box { var a = 1 }
        let graph = Graph(); let sg = graph.makeSubgraph()
        let source = graph.withCurrent(sg) { Attribute(value: 1) }
        let box = graph.withCurrent(sg) { Attribute(value: Box()) }
        let map = graph.withCurrent(sg) { graph.makeMap(source) { $0 + 1 } }
        let focus = graph.withCurrent(sg) { graph.makeFocus(box, keyPath: \.a) }
        #expect(raw(map.erased) == 3)
        #expect(raw(focus.erased) == 3)
        _ = graph.value(of: map); _ = graph.value(of: focus)
        #expect(raw(map.erased) == 8)
        #expect(raw(focus.erased) == 8)
        graph.setValue(2, for: source); graph.setValue(Box(a: 2), for: box)
        #expect(raw(map.erased) == 9)
        #expect(raw(focus.erased) == 9)
        _ = graph.value(of: map); _ = graph.value(of: focus)
        #expect(raw(map.erased) == 8)
        #expect(raw(focus.erased) == 8)
    }

    @Test func aRuleThatOverridesItsFlagsFollowsThem() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let none = graph.withCurrent(sg) { Attribute(NoFlags()) }
        let both = graph.withCurrent(sg) { Attribute(MainAndAsync()) }
        #expect(raw(none.erased) == 3)
        #expect(raw(both.erased) == 83)
        _ = graph.value(of: none); _ = graph.value(of: both)
        #expect(raw(none.erased) == 8)
        #expect(raw(both.erased) == 88)
    }

    @Test func anIndirectAttributeReportsTheStateOfItsSource() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let input = graph.withCurrent(sg) { Attribute(value: 1) }
        let rule = graph.withCurrent(sg) { Attribute(PlainRule(input: input)) }
        let indirect = graph.withCurrent(sg) { IndirectAttribute(source: rule) }
        #expect(raw(indirect.identifier) == 83)
        _ = graph.value(of: rule)
        #expect(raw(indirect.identifier) == 88)
    }
}
