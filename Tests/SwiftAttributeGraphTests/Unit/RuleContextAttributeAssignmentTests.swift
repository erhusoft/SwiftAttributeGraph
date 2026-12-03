import Testing
@testable import SwiftAttributeGraph

/// What native AttributeGraph (macOS 15.8.3) does when `RuleContext.attribute` is assigned. The native accessors only move the
/// attribute id held by the context (getter `0x1b1a7b5f8`, setter `0x1b1a7b5fc`): the copy refers to the new attribute, the
/// original context is untouched, and `update(body:)` / `changedValue` / `valueAndFlags` use the assigned attribute, while
/// `value` / `hasValue` still go to the node that is evaluating. Measured with isolated probes in Debug and Release in four
/// situations (own evaluation, another rule's evaluation, `update {}` outside an evaluation, outside any update).
@Suite struct RuleContextAttributeAssignmentTests {
    private final class Box { var current: AnyAttribute?; var tRuns = 0 }

    /// The copy reports the assigned attribute and the original does not move (outside any update).
    @Test func assignmentChangesOnlyTheCopy() {
        let graph = Graph()
        let r = graph.makeRule { 1 }
        let t = graph.makeRule { 2 }
        let original = RuleContext(attribute: r)
        var copy = original
        copy.attribute = t
        #expect(copy.attribute == t)
        #expect(original.attribute == r)
    }

    /// `update(body:)` runs as the assigned attribute, whatever the context in which the body is called.
    @Test func updateBodyRunsAsTheAssignedAttribute() {
        let graph = Graph()
        let r = graph.makeRule { 1 }
        let t = graph.makeRule { 2 }
        var context = RuleContext(attribute: r)
        context.attribute = t
        let box = Box()
        context.update { box.current = Graph.currentAttribute }
        #expect(box.current == t.erased)
        let unchanged = Box()
        RuleContext(attribute: r).update { unchanged.current = Graph.currentAttribute }
        #expect(unchanged.current == r.erased)
    }

    /// A write through `value` of a reassigned copy still goes to the node that is evaluating, not to the assigned attribute.
    @Test func valueWritesThroughAReassignedContextGoToTheEvaluatingNode() {
        let graph = Graph()
        let t = graph.makeRule { 100 }
        let r = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            var other = c
            other.attribute = t
            other.value = 55
        }
        #expect(graph.value(of: r) == 55)
        #expect(graph.value(of: t) == 100)
    }

    /// Native records the dependency of `changedValue(of:)` on the attribute the context holds (`0x1b1a6d834` takes it as the
    /// reader), also when the context was never reassigned and in all four situations (`ra … uc`: `tRuns` 2 in native,
    /// 1 in the engine, which records the read on the evaluating node). Open: the engine only knows the evaluating frame.
    @Test func aReadThroughAContextBelongsToTheContextsAttribute() {
        withKnownIssue("the engine records the dependency on the evaluating node, native on the context's attribute") {
            let graph = Graph()
            let a = graph.makeInput(1)
            let box = Box()
            let t = graph.makeRule { () -> Int in box.tRuns += 1; return 100 }
            let r = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
                _ = a.value
                _ = RuleContext(attribute: t).changedValue(of: a)
                c.value = 1
            }
            _ = graph.value(of: t); _ = graph.value(of: r)
            graph.setValue(2, for: a)
            _ = graph.value(of: r)
            _ = graph.value(of: t)
            #expect(box.tRuns == 2)
        }
    }

    /// Native `_AGGraphGetInputValue` (`0x1b1a6d834`) adds the edge to the reader the caller names and, when the source changes
    /// between two reads made for a reader that is not running, keeps the edge flagged as changed: the reader runs again
    /// (probe `rb`: `tRuns` 2 in native; the second read must not move the version the edge saw).
    @Test func aSecondExternalReadDoesNotHideAChangeFromTheReader() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let box = Box()
        let t = graph.makeRule { () -> Int in box.tRuns += 1; return 100 }
        _ = graph.value(of: t)
        _ = graph.inputValue(of: a, for: t.erased)
        graph.setValue(2, for: a)
        _ = graph.inputValue(of: a, for: t.erased)
        _ = graph.value(of: t)
        #expect(box.tRuns == 2)
    }
}
