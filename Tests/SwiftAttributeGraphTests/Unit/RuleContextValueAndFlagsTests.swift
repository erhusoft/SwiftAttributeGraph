import Testing
@testable import SwiftAttributeGraph

/// `RuleContext.valueAndFlags(of:options:)` and `RuleContext.changedValue(of:options:)` (native `RuleContext`, Swift
/// interface). Inside a rule they read the input as a dependency and report its change, like the attribute forms.
@Suite struct RuleContextValueAndFlagsTests {
    @Test func valueAndFlagsReportsTheChangedBitForTheRule() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var flags: [AGChangedValueFlags] = []
        let rule = graph.makeStatefulRule(initialValue: 0) { (context: inout RuleContext<Int>) in
            let read = context.valueAndFlags(of: source)
            flags.append(read.flags)
            context.value = read.value
        }
        _ = graph.value(of: rule)
        graph.setValue(2, for: source)
        _ = graph.value(of: rule)
        #expect(flags == [.changed, .changed])
    }

    @Test func changedValueAcceptsOptionsAndReportsTheChange() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var changes: [Bool] = []
        let rule = graph.makeStatefulRule(initialValue: 0) { (context: inout RuleContext<Int>) in
            let read = context.changedValue(of: source, options: [])
            changes.append(read.changed)
            context.value = read.value
        }
        _ = graph.value(of: rule)
        #expect(changes == [true])
    }

    @Test func ruleContextAndAnyRuleContextOption4MatchesValueRefAndCreatesNoEdge() {
        let graph = Graph()
        let input = graph.makeInput(5)
        let dirtyRule = graph.makeRule { input.value * 2 }

        var runs = 0
        var rcInput = true
        var rcDirtyFirst = false
        var rcDirtySecond = true
        var anyInput = true
        let consumer = graph.makeStatefulRule(initialValue: 0) { (context: inout RuleContext<Int>) in
            runs += 1
            rcInput = context.changedValue(of: input, options: .incrementGraphVersion).changed
            rcDirtyFirst = context.changedValue(of: dirtyRule, options: .incrementGraphVersion).changed
            rcDirtySecond = context.changedValue(of: dirtyRule, options: .incrementGraphVersion).changed
            let erased = AnyRuleContext(context)
            anyInput = erased.changedValue(of: input, options: .incrementGraphVersion).changed
            context.value = input.changedValue(options: .incrementGraphVersion).value
        }

        #expect(graph.value(of: consumer) == 5)
        #expect(rcInput == false)
        #expect(rcDirtyFirst == true)
        #expect(rcDirtySecond == false)
        #expect(anyInput == false)

        // Option 4 must not create a dependency edge on consumer.
        graph.setValue(9, for: input)
        #expect(graph.value(of: consumer) == 5)
        #expect(runs == 1)
    }
}
