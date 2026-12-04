import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Writing a rule attribute.
///
/// Native `AG::Graph::value_set` (15.8.3, `0x1b1a56d78`) stops when the node has an input edge and a value (`can only set initial value
/// of computed attributes`). Otherwise `value_set_internal` (`0x1b1a54b5c`…`0x1b1a54f1c`) compares, stores the value, sets the
/// value-initialized bit on a first value and marks the output edges changed; it never touches the node's own dirty bits, and
/// `value_set` then dirties the readers. So a rule that never ran is still dirty and runs on its next read, a rule that ran without
/// inputs keeps the written value, and a rule that was invalidated stays dirty and runs again.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes, `setValue`, `value` and `wrappedValue`
/// setters equal) in `tools/GraphContinuationProbe/Results/WriteParity-2026-12-03` (`out-base/*.native.txt`, cases `r*` and
/// `uRuleRanNoInputs`).
@Suite struct RuleWriteTests {
    final class Counter { var runs = 0 }
    struct Seven: Rule { let counter: Counter; var value: Int { counter.runs += 1; return 7 } }
    struct StatefulSeven: StatefulRule {
        typealias Value = Int
        let counter: Counter
        func updateValue() { counter.runs += 1; value = 7 }
    }
    struct Echo: Rule { var source: Attribute<Int>; let counter: Counter; var value: Int { counter.runs += 1; return source.value } }
    struct Doubler: Rule { var source: Attribute<Int>; var value: Int { source.value * 2 } }

    // MARK: - A rule without inputs that ran keeps what is written

    /// `rRanNoInputs`: `w=T,state=88 read=50,runs=1,state=88`.
    @Test func ruleWithoutInputsThatRanKeepsTheWrittenValue() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        #expect(rule.setValue(50))
        #expect(rule.valueState.rawValue == 88)
        #expect(rule.value == 50)
        #expect(counter.runs == 1)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rRanNoInputsObserved`: the reader is dirtied (`oState=89`) and runs again, and reads the written value without running the rule:
    /// `ec=2,read=50,runs=1,state=88`.
    @Test func readerOfARuleWithoutInputsReadsTheWrittenValue() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter(), readerCounter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        let reader = sub.apply { Attribute(Echo(source: rule, counter: readerCounter)) }
        _ = reader.value
        #expect(rule.setValue(50))
        #expect(reader.valueState.rawValue == 89)
        #expect(reader.value == 50)
        #expect(readerCounter.runs == 2)
        #expect(rule.value == 50)
        #expect(counter.runs == 1)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rRanNoInputsTwice`: `w1=T,read=50 w2=T,read=60,runs=1`.
    @Test func ruleWithoutInputsKeepsEachWrite() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        #expect(rule.setValue(50))
        #expect(rule.value == 50)
        #expect(rule.setValue(60))
        #expect(rule.value == 60)
        #expect(counter.runs == 1)
    }

    /// `rRanNoInputsLaterReader`: a reader made after the write reads it: `echo=50,runs=1`.
    @Test func laterReaderOfARuleWithoutInputsReadsTheWrittenValue() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        #expect(rule.setValue(50))
        let reader = sub.apply { Attribute(Echo(source: rule, counter: Counter())) }
        #expect(reader.value == 50)
        #expect(counter.runs == 1)
    }

    /// `rStatefulRanNoInputs`: the same for a `StatefulRule`: `w=T,state=88 read=50,runs=1,state=88`.
    @Test func statefulRuleWithoutInputsThatRanKeepsTheWrittenValue() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(StatefulSeven(counter: counter)) }
        _ = rule.value
        #expect(rule.setValue(50))
        #expect(rule.valueState.rawValue == 88)
        #expect(rule.value == 50)
        #expect(counter.runs == 1)
    }

    /// `uRuleRanNoInputs`: written from inside another rule's body (COVERAGE #20): `w=T,target=50 runs=1,state=88`.
    @Test func ruleWithoutInputsWrittenDuringAnUpdateKeepsTheWrittenValue() {
        final class Log { var result: Bool? }
        struct Writes: Rule {
            var source: Attribute<Int>; let target: Attribute<Int>; let log: Log
            var value: Int { let s = source.value; log.result = target.setValue(50); return s }
        }
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter(), log = Log()
        let target = sub.apply { Attribute(Seven(counter: counter)) }
        _ = target.value
        let rule = sub.apply { Attribute(Writes(source: Attribute(value: 1), target: target, log: log)) }
        _ = rule.value
        #expect(log.result == true)
        #expect(target.value == 50)
        #expect(counter.runs == 1)
        #expect(target.valueState.rawValue == 88)
    }

    // MARK: - Already equal to native

    /// `rRanNoInputsEqual`: `w=F,read=7,runs=1,state=88`.
    @Test func equalWriteToARuleWithoutInputsChangesNothing() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        #expect(!rule.setValue(7))
        #expect(rule.value == 7)
        #expect(counter.runs == 1)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rRanNoInputsInvalidated`: an invalidated rule stays dirty after the write and runs again:
    /// `inv=219 w=T,state=219 read=7,runs=2,state=88`.
    @Test func invalidatedRuleRunsAgainAfterAWrite() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        rule.invalidateValue()
        #expect(rule.valueState.rawValue == 219)
        #expect(rule.setValue(50))
        #expect(rule.valueState.rawValue == 219)
        #expect(rule.value == 7)
        #expect(counter.runs == 2)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rWrittenThenInvalidated`: `w=T,read=7,runs=2,state=88`.
    @Test func ruleInvalidatedAfterAWriteRunsAgain() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        _ = rule.value
        #expect(rule.setValue(50))
        rule.invalidateValue()
        #expect(rule.value == 7)
        #expect(counter.runs == 2)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rNotRunPlain`: a rule that never ran still runs on its next read: `w=T,state=91 read=7,runs=1,state=88`.
    @Test func ruleThatNeverRanRunsAfterAWrite() {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph), counter = Counter()
        let rule = sub.apply { Attribute(Seven(counter: counter)) }
        #expect(rule.setValue(50))
        #expect(rule.valueState.rawValue == 91)
        #expect(rule.value == 7)
        #expect(counter.runs == 1)
        #expect(rule.valueState.rawValue == 88)
    }

    /// `rNotRunInput`, `rNotRunAddInput`: the same with an input, read or added with `addInput`: `w=T,state=91 read=2,state=88`.
    @Test(arguments: [false, true]) func ruleWithAnInputThatNeverRanRunsAfterAWrite(addingInput: Bool) {
        let graph = Graph(); defer { withExtendedLifetime(graph) {} }
        let sub = Subgraph(graph: graph)
        let source = sub.apply { Attribute(value: 1) }
        let rule = sub.apply { Attribute(Doubler(source: source)) }
        if addingInput { rule.addInput(source, options: [], token: 0) }
        #expect(rule.setValue(50))
        #expect(rule.valueState.rawValue == 91)
        #expect(rule.value == 2)
        #expect(rule.valueState.rawValue == 88)
    }

    /// Makes a rule with an input, runs it, optionally changes the input, and writes the rule.
    static func writeRuleThatRan(dirty: Bool) {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let source = sub.apply { Attribute(value: 1) }
        let rule = sub.apply { Attribute(Doubler(source: source)) }
        _ = rule.value
        if dirty { _ = source.setValue(2) }
        _ = rule.setValue(50)
        withExtendedLifetime(graph) {}
    }

    /// `rRanWithInputs`: a rule with an input edge and a value stops.
    @Test func ruleWithAnInputThatRanStops() async {
        await #expect(processExitsWith: .failure) { RuleWriteTests.writeRuleThatRan(dirty: false) }
    }

    /// `rRanWithInputsDirty`: the same after its input changed (state 89).
    @Test func dirtyRuleWithAnInputThatRanStops() async {
        await #expect(processExitsWith: .failure) { RuleWriteTests.writeRuleThatRan(dirty: true) }
    }
}
