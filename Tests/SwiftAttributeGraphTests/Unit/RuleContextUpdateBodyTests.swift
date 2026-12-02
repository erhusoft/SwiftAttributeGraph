import Testing
@testable import SwiftAttributeGraph

/// `RuleContext.update(body:)`. Measured on macOS 15.8 (two steps): inside the body the current attribute is the context's
/// attribute, and a dependency read inside the body is recorded for the context's attribute, not for the caller.
@Suite struct RuleContextUpdateBodyTests {
    @Test func insideTheBodyTheCurrentAttributeIsTheContextsAttribute() {
        let graph = Graph()
        var saved: RuleContext<Int>? = nil
        let ruleA = graph.makeStatefulRule(initialValue: 0) { (context: inout RuleContext<Int>) in
            saved = context
        }
        _ = graph.value(of: ruleA)
        var inside: AnyAttribute? = nil
        let ruleB = graph.makeRule { () -> Int in
            saved?.update(body: { inside = Graph.currentAttribute })
            return 1
        }
        _ = graph.value(of: ruleB)
        #expect(inside == ruleA.erased)
    }

    @Test func aDependencyReadInsideTheBodyBelongsToTheContextsAttribute() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var saved: RuleContext<Int>? = nil
        var runsA = 0
        let ruleA = graph.makeStatefulRule(initialValue: 0) { (context: inout RuleContext<Int>) in
            runsA += 1
            saved = context
        }
        _ = graph.value(of: ruleA)
        var runsB = 0
        let ruleB = graph.makeRule { () -> Int in
            runsB += 1
            saved?.update(body: { _ = graph.value(of: source) })
            return 1
        }
        _ = graph.value(of: ruleB)
        graph.setValue(2, for: source)
        _ = graph.value(of: ruleA)
        _ = graph.value(of: ruleB)
        #expect(runsA == 2)
        #expect(runsB == 1)
    }

    @Test func outsideAnActiveUpdateRuleContextSetsCurrentAttributeAndThreadUpdatingCounters() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s2 = Subgraph(graph: g2)
        let rule = s2.apply { g2.makeRule { 42 } }
        let ctx = RuleContext(attribute: rule)

        #expect(AnyAttribute.current == nil)
        #expect(Graph.currentAttribute == nil)
        #expect(g1.counter(for: .threadUpdating) == 0)
        #expect(g1.counter(for: .contextThreadUpdating) == 0)
        #expect(g2.counter(for: .threadUpdating) == 0)
        #expect(g2.counter(for: .contextThreadUpdating) == 0)

        var sawAnyCurrent: AnyAttribute?
        var sawGraphCurrent: AnyAttribute?
        var g1TU: UInt64 = 99
        var g1CTU: UInt64 = 99
        var g2TU: UInt64 = 99
        var g2CTU: UInt64 = 99
        ctx.update {
            sawAnyCurrent = AnyAttribute.current
            sawGraphCurrent = Graph.currentAttribute
            g1TU = g1.counter(for: .threadUpdating)
            g1CTU = g1.counter(for: .contextThreadUpdating)
            g2TU = g2.counter(for: .threadUpdating)
            g2CTU = g2.counter(for: .contextThreadUpdating)
        }

        #expect(sawAnyCurrent == rule.erased)
        #expect(sawGraphCurrent == rule.erased)
        #expect(g1TU == 1)
        #expect(g1CTU == 0)
        #expect(g2TU == 1)
        #expect(g2CTU == 1)

        #expect(AnyAttribute.current == nil)
        #expect(Graph.currentAttribute == nil)
        #expect(g1.counter(for: .threadUpdating) == 0)
        #expect(g2.counter(for: .threadUpdating) == 0)
        #expect(g2.counter(for: .contextThreadUpdating) == 0)
        withExtendedLifetime((g1, g2, s2)) {}
    }

    @Test func outsideAnActiveUpdateAnyRuleContextSetsCurrentAttributeAndCountersAndRecordsDependencies() {
        let graph = Graph()
        let source = graph.makeInput(10)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return 40 + runs }
        #expect(graph.value(of: rule) == 41)

        let anyCtx = AnyRuleContext(attribute: rule.erased)
        var sawCurrent: AnyAttribute?
        var tu: UInt64 = 0
        var ctu: UInt64 = 0
        anyCtx.update {
            sawCurrent = AnyAttribute.current
            tu = graph.counter(for: .threadUpdating)
            ctu = graph.counter(for: .contextThreadUpdating)
            _ = source.value
        }

        #expect(sawCurrent == rule.erased)
        #expect(tu == 1)
        #expect(ctu == 1)
        #expect(AnyAttribute.current == nil)
        #expect(graph.counter(for: .threadUpdating) == 0)

        graph.setValue(20, for: source)
        #expect(graph.value(of: rule) == 42)
        #expect(runs == 2)
    }

    @Test func nestedUpdateInsideAnotherRuleRestoresOuterContextOnExit() {
        let graph = Graph()
        let ruleA = graph.makeRule { 1 }
        var before: AnyAttribute?
        var inside: AnyAttribute?
        var after: AnyAttribute?
        let ruleB = graph.makeRule { () -> Int in
            before = AnyAttribute.current
            RuleContext(attribute: ruleA).update {
                inside = AnyAttribute.current
            }
            after = AnyAttribute.current
            return 2
        }
        #expect(graph.value(of: ruleB) == 2)
        #expect(before == ruleB.erased)
        #expect(inside == ruleA.erased)
        #expect(after == ruleB.erased)
    }

    @Test func outputValueStopsWhenNodeIsOnlyInScopedWithUpdateAndNotEvaluatingItsValue() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let rule = graph.makeRule { 42 }
            _ = graph.value(of: rule)
            RuleContext(attribute: rule).update {
                let _: UnsafePointer<Int>? = Graph.outputValue()
            }
        }
    }

    @Test func updateOnIndirectAttributeStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let source = graph.makeInput(10)
            let indirect = graph.makeIndirect(source)
            RuleContext(attribute: indirect).update {
                _ = AnyAttribute.current
            }
        }
    }

    @Test func anyRuleContextUpdateOnIndirectAttributeStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let source = graph.makeInput(10)
            let indirect = graph.makeIndirect(source)
            AnyRuleContext(attribute: indirect.erased).update {
                _ = AnyAttribute.current
            }
        }
    }
}
