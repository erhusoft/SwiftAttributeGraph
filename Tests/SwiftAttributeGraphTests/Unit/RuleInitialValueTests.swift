import Testing
@testable import SwiftAttributeGraph

/// What `initialValue` does for a stateful rule, measured against native AttributeGraph (macOS 15.8.3) with isolated probes in
/// Debug and Release (same results in both).
///
/// Measured:
/// - The static `StatefulRule.initialValue` is not installed by the graph: in the first run `hasValue` is false and a run that
///   does not write stops the program (native rc 134). `StatefulRule._updateDefault` (`0x1b1a74a5c`; no caller in the
///   framework, only a data reference) is what installs it: it reads `Self.initialValue` and, when it is not nil, stores it with
///   `_AGGraphSetOutputValue` through `sub_1b1a74cdc` → `FUN_1b1a74d90`.
/// - The public `Attribute.init(body:value:flags:update:)` hands the node a value at creation: with it the rule has a value
///   (value state `88`) and, until it is made dirty, never runs. Made dirty with `invalidateValue()` (value state `219`) the first
///   run sees `hasValue == true` with that value, a run that does not write keeps it, and writes through `RuleContext.value` replace
///   it. The engine has no such initializer: `makeStatefulRule(initialValue:)` is the closest thing, and the two are compared
///   here as an inference (same observable run behavior, not the same API).
@Suite struct RuleInitialValueTests {
    private final class Log { var lines: [String] = []; var readerRuns = 0 }

    private struct TypeRule: StatefulRule {
        typealias Value = Int
        static var initialValue: Int? { 5 }
        let body: (RuleContext<Int>) -> Void
        mutating func updateValue() { body(context) }
    }

    /// Runs a rule built either as a type (`TypeRule`, static `initialValue` 5) or as a closure with `initialValue: 5`, and records
    /// each run as `hasValueBefore valueBefore hasValueAfter valueAfter`.
    private func scenario(closure: Bool, write: @escaping (RuleContext<Int>, Attribute<Int>) -> Void) -> (log: Log, value1: Int, value2: Int, runs: Int, readerRuns: Int) {
        let graph = Graph()
        let input = graph.makeInput(1)
        let log = Log()
        var runs = 0
        var rule: Attribute<Int>!
        let body: (RuleContext<Int>) -> Void = { c in
            runs += 1
            _ = input.value
            var line = "run\(runs) before=\(c.hasValue ? String(c.value) : "none")"
            if runs == 1 { write(c, rule) } else { c.value = c.value + 1 }
            line += " after=\(c.hasValue ? String(c.value) : "none")"
            log.lines.append(line)
        }
        rule = closure
            ? graph.makeStatefulRule(initialValue: 5) { (c: inout RuleContext<Int>) in body(c) }
            : graph.makeStatefulRule(TypeRule(body: body))
        let reader = graph.makeRule { () -> Int in log.readerRuns += 1; return rule.value + 1000 }
        let value1 = graph.value(of: reader) - 1000
        _ = graph.value(of: rule)
        graph.setValue(2, for: input)
        let value2 = graph.value(of: reader) - 1000
        return (log, value1, value2, runs, log.readerRuns)
    }

    // MARK: Static initialValue is ignored by the graph (equal to native)

    @Test func theStaticInitialValueIsNotInstalledAndAWriteIsNeeded() {
        let r = scenario(closure: false) { c, _ in c.value = 20 }
        #expect(r.log.lines == ["run1 before=none after=20", "run2 before=20 after=21"])
        #expect((r.value1, r.value2, r.runs, r.readerRuns) == (20, 21, 2, 2))
    }

    @Test func theLastWriteOfTheFirstRunWinsAcrossContexts() {
        let r = scenario(closure: false) { c, rule in c.value = 20; RuleContext(attribute: rule).value = 30 }
        #expect(r.log.lines == ["run1 before=none after=30", "run2 before=30 after=31"])
        #expect((r.value1, r.value2) == (30, 31))
    }

    @Test func writingTheInitialValueItselfIsAValueNativeKeeps() {
        let r = scenario(closure: false) { c, _ in c.value = 5 }
        #expect(r.log.lines == ["run1 before=none after=5", "run2 before=5 after=6"])
        #expect((r.value1, r.value2) == (5, 6))
    }

    @Test func aFirstRunThatDoesNotWriteStopsTheProgramEvenWithAStaticInitialValue() async {
        await #expect(processExitsWith: .failure) {
            struct NoWrite: StatefulRule {
                typealias Value = Int
                static var initialValue: Int? { 5 }
                mutating func updateValue() {}
            }
            let graph = Graph()
            _ = graph.value(of: graph.makeStatefulRule(NoWrite()))
        }
    }

    // MARK: The value a closure rule starts from (same run behavior as native `value:` + `invalidateValue()`)

    @Test func theClosureInitialValueIsSeenByTheFirstRunAndKeptWhenNotWritten() {
        let r = scenario(closure: true) { _, _ in }
        #expect(r.log.lines == ["run1 before=5 after=5", "run2 before=5 after=6"])
        #expect((r.value1, r.value2, r.runs, r.readerRuns) == (5, 6, 2, 2))
    }

    @Test func aWriteReplacesTheClosureInitialValue() {
        let r = scenario(closure: true) { c, _ in c.value = 20 }
        #expect(r.log.lines == ["run1 before=5 after=20", "run2 before=20 after=21"])
        #expect((r.value1, r.value2) == (20, 21))
    }

    @Test func theLastWriteWinsAfterTheClosureInitialValue() {
        let r = scenario(closure: true) { c, rule in c.value = 20; RuleContext(attribute: rule).value = 30 }
        #expect(r.log.lines == ["run1 before=5 after=30", "run2 before=30 after=31"])
        #expect((r.value1, r.value2) == (30, 31))
    }

    @Test func writingTheClosureInitialValueItselfStillRunsTheNextRun() {
        let r = scenario(closure: true) { c, _ in c.value = 5 }
        #expect(r.log.lines == ["run1 before=5 after=5", "run2 before=5 after=6"])
        #expect((r.value1, r.value2) == (5, 6))
    }

    // MARK: Differences (known issues)

    /// Native: a node created with a value reports it before any run (value state bit `0x08`, `88` clean, `219` made dirty);
    /// the engine keeps `initialValue` in the node box and the node has no value until the first run (state `83`). Inference:
    /// the closure `initialValue` corresponds to native `value:` plus `invalidateValue()`.
    @Test func aClosureRuleWithAnInitialValueReportsAValueBeforeItsFirstRun() {
        withKnownIssue("the initial value of a closure rule is not stored in the node until the first run") {
            let graph = Graph()
            let rule = graph.makeStatefulRule(initialValue: 5) { (c: inout RuleContext<Int>) in _ = c.hasValue }
            #expect(graph.valueState(of: rule).rawValue & 0x08 != 0)
        }
    }

    /// Native `StatefulRule._updateDefault` stores `Self.initialValue` as the output value when it is not nil (probe `ud`).
    @Test func updateDefaultInstallsTheStaticInitialValue() {
        let graph = Graph()
        let log = Log()
        let rule = graph.makeStatefulRule(TypeRule(body: { c in
            TypeRule._updateDefault(UnsafeMutableRawPointer(bitPattern: 0x10)!)
            log.lines.append("has=\(c.hasValue) value=\(c.hasValue ? c.value : -1)")
            if !c.hasValue { c.value = 1 }
        }))
        #expect(graph.value(of: rule) == 5)
        #expect(log.lines == ["has=true value=5"])
    }
}
