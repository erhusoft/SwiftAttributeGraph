import Testing
@testable import SwiftAttributeGraph

@Suite("CooperativeCancellationTests")
struct CooperativeCancellationTests {
    @Test
    func cancelUpdateMarksCurrentAndNestedFramesAndRestoresAfterExit() {
        let graph = Graph()
        let source = graph.makeInput(10)
        var innerSawCancel = false
        var outerSawCancelBeforeInner = false
        var outerSawCancelAfterInner = false

        let inner = graph.makeRule {
            let v = source.value
            graph.cancelUpdate()
            innerSawCancel = graph.updateWasCancelled
            return v + 1
        }

        let outer = graph.makeRule {
            outerSawCancelBeforeInner = graph.updateWasCancelled
            let v = inner.value
            outerSawCancelAfterInner = graph.updateWasCancelled
            return v * 2
        }

        #expect(graph.value(of: outer) == 22)
        #expect(outerSawCancelBeforeInner == false)
        #expect(innerSawCancel == true)
        #expect(outerSawCancelAfterInner == true)
        #expect(graph.frames.isEmpty)
    }

    @Test
    func cancelledEvaluationKeepsNodeDirtyAndRetriesOnNextRead() {
        let graph = Graph()
        let source = graph.makeInput(10)
        var shouldCancel = true
        var runs = 0

        let rule = graph.makeRule {
            runs += 1
            let v = source.value
            if shouldCancel {
                graph.cancelUpdate()
                return -1
            }
            return v * 3
        }

        // First read is cancelled: rule runs, node stays dirty for retry.
        _ = graph.value(of: rule)
        #expect(runs == 1)
        #expect(graph.table.state[Int(rule.id.index)] & NodeState.dirty != 0)

        // Next read without cancelling retries and cleans dirty.
        shouldCancel = false
        #expect(graph.value(of: rule) == 30)
        #expect(runs == 2)
        #expect(graph.table.state[Int(rule.id.index)] & NodeState.dirty == 0)
    }

    @Test
    func cancellingInDirtyInputPreventsPendingParentRuleFromStarting() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var shouldCancel = true
        var parentRuns = 0

        let child = graph.makeRule {
            let v = source.value
            if shouldCancel { graph.cancelUpdate() }
            return v + 10
        }
        let parent = graph.makeRule {
            parentRuns += 1
            return child.value * 2
        }

        // First evaluation without cancel establishes dependency parent -> child.
        shouldCancel = false
        #expect(graph.value(of: parent) == 22)
        #expect(parentRuns == 1)

        // Dirty child and cancel during child's re-evaluation: parent must not start.
        shouldCancel = true
        graph.setValue(2, for: source)
        _ = graph.value(of: parent)
        #expect(parentRuns == 1)
        #expect(graph.table.state[Int(parent.id.index)] & NodeState.dirty != 0)

        // Retry without cancel: parent runs once with updated child value (2 + 10) * 2 = 24.
        shouldCancel = false
        #expect(graph.value(of: parent) == 24)
        #expect(parentRuns == 2)
    }

    @Test func cancellingResumableRuleWithPreviousValuePreservesConfirmedValueAndRetries() {
        struct ResumableAdder: ResumableRule {
            typealias Value = Int
            static var initialValue: Int? { nil }
            let graph: Graph
            let source: Attribute<Int>
            let shouldCancel: () -> Bool

            mutating func resume(_ context: inout ResumableRuleContext<Int>) -> RuleStep {
                let v = source.value
                if shouldCancel() { graph.cancelUpdate() }
                context.value = v + 10
                return .finished
            }
        }

        let graph = Graph()
        let source = graph.makeInput(1)
        var shouldCancel = false
        let attr = graph.makeResumableRule(ResumableAdder(graph: graph, source: source, shouldCancel: { shouldCancel }))

        #expect(graph.value(of: attr) == 11)
        let confirmedVersion = graph.table.versions[Int(attr.id.index)]

        shouldCancel = true
        graph.setValue(2, for: source)
        #expect(graph.value(of: attr) == 11)
        #expect(graph.table.versions[Int(attr.id.index)] == confirmedVersion)
        #expect(graph.table.state[Int(attr.id.index)] & (NodeState.dirty | NodeState.pending) == (NodeState.dirty | NodeState.pending))

        shouldCancel = false
        #expect(graph.value(of: attr) == 12)
        #expect(graph.table.versions[Int(attr.id.index)] == confirmedVersion &+ 1)
        #expect(graph.table.state[Int(attr.id.index)] & NodeState.dirty == 0)
    }

    @Test func cancellingResumableRuleWithoutPreviousValueKeepsProvisionalValueAndRetries() {
        struct FirstRunResumable: ResumableRule {
            typealias Value = Int
            static var initialValue: Int? { nil }
            let graph: Graph
            let source: Attribute<Int>
            let shouldCancel: () -> Bool

            mutating func resume(_ context: inout ResumableRuleContext<Int>) -> RuleStep {
                let v = source.value
                if shouldCancel() { graph.cancelUpdate() }
                context.value = v + 10
                return .finished
            }
        }

        let graph = Graph()
        let source = graph.makeInput(1)
        var shouldCancel = true
        let attr = graph.makeResumableRule(FirstRunResumable(graph: graph, source: source, shouldCancel: { shouldCancel }))

        #expect(graph.value(of: attr) == 11)
        #expect(graph.table.state[Int(attr.id.index)] & NodeState.hasValue == 0)
        #expect(graph.table.state[Int(attr.id.index)] & (NodeState.dirty | NodeState.pending) == (NodeState.dirty | NodeState.pending))

        shouldCancel = false
        graph.setValue(2, for: source)
        #expect(graph.value(of: attr) == 12)
        #expect(graph.table.state[Int(attr.id.index)] & NodeState.hasValue != 0)
        #expect(graph.table.state[Int(attr.id.index)] & NodeState.dirty == 0)
    }

    @Test func statefulRuleInternalMutationsAreNotRolledBackOnCancellation() {
        struct CountingStatefulRule: StatefulRule {
            typealias Value = Int
            static var initialValue: Int? { nil }
            let graph: Graph
            let source: Attribute<Int>
            let shouldCancel: () -> Bool
            var attempts = 0

            mutating func updateValue() {
                attempts += 1
                let v = source.value
                if shouldCancel() { graph.cancelUpdate() }
                context.value = v + attempts * 100
            }
        }

        let graph = Graph()
        let source = graph.makeInput(1)
        var shouldCancel = false
        let attr = graph.makeStatefulRule(CountingStatefulRule(graph: graph, source: source, shouldCancel: { shouldCancel }))

        #expect(graph.value(of: attr) == 101)
        let confirmedVersion = graph.table.versions[Int(attr.id.index)]

        // The cancelled attempt mutates `attempts` to 2. Native AttributeGraph stores the value it returned (202) as usual, so its version moves (`ver39`),
        // and keeps the node dirty with the changed input marked.
        shouldCancel = true
        graph.setValue(2, for: source)
        #expect(graph.value(of: attr) == 202)
        #expect(graph.table.versions[Int(attr.id.index)] == confirmedVersion &+ 1)

        // Retry mutates `attempts` to 3 (no rollback of internal rule state) and publishes 302.
        shouldCancel = false
        #expect(graph.value(of: attr) == 302)
        #expect(graph.table.versions[Int(attr.id.index)] == confirmedVersion &+ 2)
    }

    @Test func retryProducingSameValueAfterCancellationDoesNotBumpVersionOrPropagate() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var shouldCancel = false
        var parentRuns = 0

        let child = graph.makeRule {
            let v = source.value
            if shouldCancel { graph.cancelUpdate() }
            return v * 0 + 10
        }
        let parent = graph.makeRule {
            parentRuns += 1
            return child.value + 1
        }

        #expect(graph.value(of: parent) == 11)
        #expect(parentRuns == 1)
        let childVersion = graph.table.versions[Int(child.id.index)]

        shouldCancel = true
        graph.setValue(2, for: source)
        #expect(graph.value(of: child) == 10)
        #expect(graph.table.versions[Int(child.id.index)] == childVersion)

        shouldCancel = false
        #expect(graph.value(of: parent) == 11)
        #expect(graph.table.versions[Int(child.id.index)] == childVersion)
        #expect(parentRuns == 1)
    }

    @Test func cancelledRuleWritesReturnedValueAndRetriesOnNextRead() {
        let graph = Graph()
        let a = graph.makeInput(Int64(10))
        var shouldCancel = false
        var runs = 0
        let r = graph.makeRule {
            runs += 1
            let v = a.value * 2
            if shouldCancel {
                graph.cancelUpdate()
                return Int64(999)
            }
            return v
        }

        #expect(graph.value(of: r) == 20)
        #expect(runs == 1)

        graph.setValue(50, for: a)
        shouldCancel = true
        #expect(graph.value(of: r) == 999)
        #expect(runs == 2)

        shouldCancel = false
        #expect(graph.value(of: r) == 100)
        #expect(runs == 3)
    }
}

/// What the decompiled `UpdateStack::update` of native 15.8.3 does when the frame of the rule that ran is cancelled: it leaves the node dirty but clears
/// its pending bit, and it keeps the `changed` bit of the input edges. The node runs again on the next read only if an input edge is still marked, so a rule
/// that read nothing before cancelling is not run again (fuzzer `FUZZ_CANCEL`, seeds 9, 16, 28 and the 3,298 sequences that look like them).
@Suite("CancellationOfARuleThatReadNothing")
struct CancellationOfARuleThatReadNothingTests {
    @Test func aCancelledRuleWithNoInputsKeepsItsValueAndIsNotRunAgain() {
        let graph = Graph()
        var runs = 0
        var shouldCancel = true
        let rule = graph.makeRule { () -> Int in
            runs += 1
            if shouldCancel { graph.cancelUpdate(); return -1 }
            return 5
        }
        #expect(graph.value(of: rule) == -1)
        #expect(rule.hasValue)
        shouldCancel = false
        #expect(graph.value(of: rule) == -1)
        #expect(runs == 1)
    }

    @Test func aCancelledRuleThatReadAnInputIsRunAgainOnTheNextRead() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var runs = 0
        var shouldCancel = true
        let rule = graph.makeRule { () -> Int in
            runs += 1
            let v = source.value
            if shouldCancel { graph.cancelUpdate(); return -1 }
            return v + 10
        }
        #expect(graph.value(of: rule) == -1)
        shouldCancel = false
        #expect(graph.value(of: rule) == 11)
        #expect(runs == 2)
    }
}

/// `ver39` (4a) on native 15.8.3: a rule that read inputs and was cancelled runs again on the next read only when one of those inputs had changed when the run
/// began (or the rule had no value, so its edges are new). A rule whose inputs did not change, run again by `invalidateValue()`, stays clean.
@Suite("CancellationOfARuleThatReadInputs")
struct CancellationOfARuleThatReadInputsTests {
    private func make(shouldCancel: @escaping () -> Bool, runs: @escaping () -> Void) -> (Graph, Attribute<Int>, Attribute<Int>) {
        let graph = Graph()
        let input = graph.makeInput(1)
        let rule = graph.makeRule { () -> Int in
            runs()
            let v = input.value
            if shouldCancel() { graph.cancelUpdate() }
            return v
        }
        return (graph, input, rule)
    }

    @Test func aCancelledRuleWhoseInputDidNotChangeStaysClean() {
        var cancel = false; var runs = 0
        let (graph, _, rule) = make(shouldCancel: { cancel }, runs: { runs += 1 })
        _ = graph.value(of: rule)
        #expect(runs == 1)
        cancel = true
        graph.invalidateValue(of: rule)
        _ = graph.value(of: rule)
        #expect(runs == 2)
        cancel = false
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func aCancelledRuleWhoseInputChangedRunsAgain() {
        var cancel = false; var runs = 0
        let (graph, input, rule) = make(shouldCancel: { cancel }, runs: { runs += 1 })
        _ = graph.value(of: rule)
        cancel = true
        graph.setValue(5, for: input)
        #expect(graph.value(of: rule) == 5)
        #expect(runs == 2)
        cancel = false
        #expect(graph.value(of: rule) == 5)
        #expect(runs == 3)
        graph.setValue(6, for: input)
        #expect(graph.value(of: rule) == 6)
        #expect(runs == 4)
    }

    @Test func aRuleCancelledOnItsFirstRunRunsAgainBecauseItsEdgesAreNew() {
        var cancel = true; var runs = 0
        let (graph, _, rule) = make(shouldCancel: { cancel }, runs: { runs += 1 })
        _ = graph.value(of: rule)
        #expect(runs == 1)
        cancel = false
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func cancelledRuleReadThroughIndirectAttributeDoesNotRetryInSameRead() {
        let graph = Graph()
        let scope = Subgraph(graph: graph)
        let input = scope.apply { Attribute(value: 10) }
        var runs = 0
        var shouldCancel = false

        let trackedRule = graph.makeRule {
            runs += 1
            let value = input.value
            if shouldCancel {
                graph.cancelUpdate()
            }
            return value &+ runs
        }
        let indirect = scope.apply { IndirectAttribute(source: trackedRule) }

        #expect(indirect.value == 11)
        #expect(runs == 1)

        graph.setValue(11, for: input)
        shouldCancel = true
        #expect(indirect.value == 13)
        #expect(runs == 2)
        #expect(trackedRule.valueState.rawValue == 89)
        scope.invalidate()
    }
}
