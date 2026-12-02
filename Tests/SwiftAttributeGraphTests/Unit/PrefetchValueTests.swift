import Testing
@testable import SwiftAttributeGraph

/// `AGGraphPrefetchValue` (`Attribute.prefetchValue()`). Measured with the `prefetch` oracle scenario on macOS 15.8: a dirty
/// rule runs during the prefetch, and the read that follows does not run it again.
@Suite struct PrefetchValueTests {
    @Test func prefetchRunsADirtyRuleOnceAndTheReadDoesNotRunItAgain() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return graph.value(of: source) + 1 }
        _ = graph.value(of: rule)
        #expect(runs == 1)

        graph.setValue(2, for: source)
        rule.prefetchValue()
        #expect(runs == 2)
        #expect(graph.value(of: rule) == 3)
        #expect(runs == 2)
    }

    @Test func prefetchSkipsEvaluationWhenDeadlineHasPassedAndLaterReadEvaluates() {
        let graph = Graph()
        let source = graph.makeInput(5)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return source.value + 1 }

        let past = ContinuousClock.now.advanced(by: .seconds(-10))
        graph.withDeadline(past) {
            rule.prefetchValue()
        }

        #expect(runs == 0)
        #expect(!rule.hasValue)
        #expect(graph.deadline == nil)
        #expect(!graph.hasDeadlinePassed)

        // Reading after the deadline scope exits evaluates normally.
        #expect(graph.value(of: rule) == 6)
        #expect(runs == 1)
        #expect(rule.hasValue)
    }

    @Test func prefetchEvaluatesNormallyWhenDeadlineIsInTheFuture() {
        let graph = Graph()
        let source = graph.makeInput(5)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return source.value + 1 }

        let future = ContinuousClock.now.advanced(by: .seconds(3600))
        graph.withDeadline(future) {
            rule.prefetchValue()
        }

        #expect(runs == 1)
        #expect(rule.hasValue)
        #expect(graph.value(of: rule) == 6)
        #expect(runs == 1)
        #expect(graph.deadline == nil)
    }

    @Test func deadlineIsRestoredAfterScopeEvenWhenEvaluationCancels() {
        let graph = Graph()
        let outerFuture = ContinuousClock.now.advanced(by: .seconds(3600))
        let innerPast = ContinuousClock.now.advanced(by: .seconds(-10))
        var sawCancelled = false
        let cancellingRule = graph.makeRule { () -> Int in
            graph.cancelUpdate()
            sawCancelled = graph.updateWasCancelled
            return 7
        }
        var targetRuns = 0
        let targetRule = graph.makeRule { () -> Int in targetRuns += 1; return 9 }

        graph.withDeadline(outerFuture) {
            graph.withDeadline(innerPast) {
                _ = graph.value(of: cancellingRule)
                targetRule.prefetchValue()
            }
            #expect(sawCancelled)
            #expect(targetRuns == 0)
            #expect(graph.deadline == outerFuture)
            #expect(!graph.hasDeadlinePassed)

            // Outer future deadline is restored, so prefetch runs now.
            targetRule.prefetchValue()
            #expect(targetRuns == 1)
        }
        #expect(graph.deadline == nil)
        #expect(graph.value(of: targetRule) == 9)
        #expect(targetRuns == 1)
    }
}
