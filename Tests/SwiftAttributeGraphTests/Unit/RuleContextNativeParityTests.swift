import Testing
@testable import SwiftAttributeGraph

/// What native AttributeGraph (macOS 15.8.3) does with `RuleContext.hasChanged`-style queries, `anyInputsChanged` and
/// `value` writes, measured with isolated probes in Debug and Release (`_AGGraphAnyInputsChanged` `0x1b1a6e7bc` →
/// `Graph::any_inputs_changed` `0x1b1a5741c`; `_AGGraphSetOutputValue` `0x1b1a6e26c`; `_AGGraphGetOutputValue`
/// `0x1b1a6e75c` → `Graph::output_value_ref` `0x1b1a574c8`).
///
/// Native has no public `hasChanged`; the edge flag it reads is the one `anyInputsChanged(excluding:)` reports for a single
/// input, so the first group checks the local `hasChanged` against that flag. 
@Suite struct RuleContextNativeParityTests {
    private final class Log { var lines: [String] = [] }

    // MARK: hasChanged in four situations (equal to native)

    /// First run, second run without change, change of a read input, change of an input the rule stopped reading.
    @Test func hasChangedInFourSituations() {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10), flag = graph.makeInput(true), tick = graph.makeInput(0)
        let log = Log()
        var run = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            run += 1
            _ = tick.value
            let readsB = flag.value
            let preA = c.hasChanged(a), preB = c.hasChanged(b)
            let changedA = c.changedValue(of: a).changed
            let changedB = readsB ? String(c.changedValue(of: b).changed) : "-"
            log.lines.append("run\(run) preA=\(preA) preB=\(preB) chgA=\(changedA) chgB=\(changedB)")
            c.value = run
        }
        _ = graph.value(of: rule)                                    // first run
        graph.setValue(1, for: tick); _ = graph.value(of: rule)      // second run, nothing the rule reads changed
        graph.setValue(2, for: tick); _ = graph.value(of: rule)
        graph.setValue(5, for: a); _ = graph.value(of: rule)         // a read input changed
        graph.setValue(false, for: flag); _ = graph.value(of: rule)  // b is not read from here on
        graph.setValue(77, for: b); graph.setValue(3, for: tick); _ = graph.value(of: rule)  // b changed, not re-read
        graph.setValue(4, for: tick); _ = graph.value(of: rule)
        #expect(log.lines == [
            "run1 preA=false preB=false chgA=true chgB=true",
            "run2 preA=false preB=false chgA=false chgB=false",
            "run3 preA=false preB=false chgA=false chgB=false",
            "run4 preA=true preB=false chgA=true chgB=false",
            "run5 preA=false preB=false chgA=false chgB=-",
            "run6 preA=false preB=false chgA=false chgB=-",
            "run7 preA=false preB=false chgA=false chgB=-",
        ])
    }

    /// An input a rule stopped reading is pruned at the end of the run: writing it does not run the rule (native and engine).
    @Test func anInputThatIsNotReadAndNotAskedAboutIsPruned() {
        let graph = Graph()
        let b = graph.makeInput(10), flag = graph.makeInput(true)
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            if flag.value { _ = b.value }
            c.value = runs
        }
        _ = graph.value(of: rule)
        graph.setValue(false, for: flag); _ = graph.value(of: rule)
        graph.setValue(77, for: b); _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    // MARK: anyInputsChanged keeps the edges it visits (native `any_inputs_changed` sets the edge's "used" bit 0x10)

    /// With every input excluded the call visits all edges, so native keeps the one of `b` although the run did not read it.
    @Test func anyInputsChangedKeepsTheEdgesItVisitsAlive() {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10), flag = graph.makeInput(true)
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            let reads = flag.value
            _ = c.anyInputsChanged(excluding: [a.erased, b.erased, flag.erased])
            _ = a.value
            if reads { _ = b.value }
            c.value = runs
        }
        _ = graph.value(of: rule)
        graph.setValue(false, for: flag); _ = graph.value(of: rule)
        graph.setValue(77, for: b); _ = graph.value(of: rule)     // native: the edge of `b` is still there
        #expect(runs == 3)
        graph.setValue(78, for: b); _ = graph.value(of: rule)
        #expect(runs == 4)
    }

    /// The scan stops at the first changed edge that is not excluded, so later edges are not marked and are pruned
    /// (native and engine agree; guards the fix above).
    @Test func anyInputsChangedStopsMarkingAtTheFirstChangedEdge() {
        let graph = Graph()
        let flag = graph.makeInput(true), a = graph.makeInput(1), b = graph.makeInput(10)
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            let reads = flag.value
            _ = c.anyInputsChanged()
            _ = a.value
            if reads { _ = b.value }
            c.value = runs
        }
        _ = graph.value(of: rule)
        graph.setValue(false, for: flag); _ = graph.value(of: rule)
        graph.setValue(77, for: b); _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    // MARK: Writes through a RuleContext(attribute:) while the rule evaluates (native: live output value of the evaluating node)

    /// Native contexts only name the attribute: `value` reads and writes the output value of the evaluating node, so a write
    /// through a second context is what the rule's own context reads next and what the attribute keeps (probe `s9`: 100).
    @Test func aWriteThroughAFreshContextIsSeenByTheRulesOwnContextAndKept() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let log = Log()
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            _ = a.value
            if runs == 1 { c.value = 1; return }
            let fresh = RuleContext(attribute: c.attribute)
            fresh.value = 100
            log.lines.append("c=\(c.value) fresh=\(fresh.value)")
        }
        #expect(graph.value(of: rule) == 1)
        graph.setValue(2, for: a)
        #expect(graph.value(of: rule) == 100)
        #expect(log.lines == ["c=100 fresh=100"])
    }

    /// The last write wins, whichever context made it (probe `s7`: `101`, the engine keeps the rule's own `11`).
    @Test func theLastWriteWinsWhicheverContextMadeIt() {
        let graph = Graph()
        let a = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            _ = a.value
            c.value = 10 + runs
            RuleContext(attribute: c.attribute).value = 100 + runs
        }
        #expect(graph.value(of: rule) == 101)
    }

    /// A write that differs from the stored value flags the readers as changed at that moment (`_AGGraphSetOutputValue`
    /// compares with the stored value, marks the output edges and copies the value), so writing the old value back does not
    /// undo it (probe `b2`: the reader runs again; the engine compares only the final value).
    @Test func writingTheOldValueBackAfterADifferentOneStillChangesTheReaders() {
        let graph = Graph()
        let a = graph.makeInput(1)
        var runs = 0, readerRuns = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            _ = a.value
            if runs == 1 { c.value = 7 } else { c.value = 8; c.value = 7 }
        }
        let reader = graph.makeRule { () -> Int in readerRuns += 1; return rule.value + 1000 }
        _ = graph.value(of: reader)
        graph.setValue(2, for: a)
        #expect(graph.value(of: reader) == 1007)
        #expect(readerRuns == 2)
    }

    /// Same for a plain rule that writes through its context and then returns the value it already had (probe `b5`).
    @Test func aPlainRuleThatWritesThenReturnsTheOldValueStillChangesTheReaders() {
        let graph = Graph()
        let a = graph.makeInput(1)
        var readerRuns = 0
        var rule: Attribute<Int>!
        rule = graph.makeRule { () -> Int in
            _ = a.value
            RuleContext(attribute: rule).value = 50
            return 5
        }
        let reader = graph.makeRule { () -> Int in readerRuns += 1; return rule.value + 1000 }
        _ = graph.value(of: reader)
        graph.setValue(2, for: a)
        #expect(graph.value(of: reader) == 1005)
        #expect(readerRuns == 2)
    }

    /// The context only names the attribute: inside another rule that is evaluating, `value`/`hasValue`/set act on the
    /// value of that other rule (the top frame), probes `b6`, `b7`.
    @Test func aContextOfAnotherAttributeActsOnTheRuleThatIsEvaluating() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let target = graph.makeStatefulRule { (c: inout RuleContext<Int>) in _ = a.value; c.value = 7 }
        _ = graph.value(of: target)
        let log = Log()
        var runs = 0
        let other = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            _ = a.value
            let named = RuleContext(attribute: target)
            if runs == 1 { c.value = 1; return }
            log.lines.append("read=\(named.value)")
            named.value = 99
        }
        _ = graph.value(of: other)
        graph.setValue(2, for: a)
        #expect(graph.value(of: other) == 99)
        #expect(graph.value(of: target) == 7)
        #expect(log.lines == ["read=1"])
    }

    /// Creating a context and running `update` without touching the value is fine natively (probe `s1`) and in the engine.
    @Test func updateWithoutTouchingTheValueDoesNothing() {
        let graph = Graph()
        let a = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in runs += 1; _ = a.value; c.value = 7 }
        #expect(graph.value(of: rule) == 7)
        RuleContext(attribute: rule).update {}
        #expect(graph.value(of: rule) == 7)
        #expect(runs == 1)
    }
}
