import Testing
@testable import SwiftAttributeGraph

/// When `RuleContext.value` (get and set) and `RuleContext.hasValue` stop the program, as native AttributeGraph does
/// (macOS 15.8.3; Ghidra on the 15.8.3 binary, probe matrix in Debug and Release with identical results).
///
/// Native `RuleContext` has no state of its own. The three accessors call `_AGGraphGetOutputValue` (`0x1b1a6e75c`, via
/// `RuleContext.get_value` `0x1b1a7b648` and `get_hasValue` `0x1b1a7b624`) and `_AGGraphSetOutputValue` (`0x1b1a6e26c`, via
/// `FUN_1b1a7bfe4`), which look at the top frame of the thread's update stack, not at the attribute the context names:
/// - no update in progress, or `AGGraphWithUpdate(nil)` ("without update"): `precondition_failure("no attribute updating")`;
/// - top frame node without the evaluating bits `0xc0` (set by `UpdateStack::update` with `|= 0x40`; `Graph::with_update`
///   `0x1b1a4f278` pushes a frame and does not set them): `"writing attribute that is not evaluating: %u"` on write,
///   `"attribute is not evaluating: %u"` (`output_value_ref` `0x1b1a574c8`) on read.
/// So a call from another rule that is evaluating does not stop (it reaches that rule's own value; not covered here, it
/// belongs to the live-value difference), and `RuleContext(attribute:)` plus `update {}` that do not touch the properties work.
///
@Suite struct RuleContextEvaluationGuardTests {

    // MARK: Native and engine stop

    @Test func valueOutsideAnyUpdate() async { await #expect(processExitsWith: .failure) { runGuardCase("outside", "value") } }
    @Test func hasValueOutsideAnyUpdate() async { await #expect(processExitsWith: .failure) { runGuardCase("outside", "has") } }
    @Test func setOutsideAnyUpdate() async { await #expect(processExitsWith: .failure) { runGuardCase("outside", "set") } }

    @Test func valueInsideUpdateOfIdleNode() async { await #expect(processExitsWith: .failure) { runGuardCase("idle-update", "value") } }
    @Test func hasValueInsideUpdateOfIdleNode() async { await #expect(processExitsWith: .failure) { runGuardCase("idle-update", "has") } }
    @Test func setInsideUpdateOfIdleNode() async { await #expect(processExitsWith: .failure) { runGuardCase("idle-update", "set") } }

    @Test func valueInsideUpdateRunFromAnotherRule() async { await #expect(processExitsWith: .failure) { runGuardCase("other-rule-update", "value") } }
    @Test func hasValueInsideUpdateRunFromAnotherRule() async { await #expect(processExitsWith: .failure) { runGuardCase("other-rule-update", "has") } }
    @Test func setInsideUpdateRunFromAnotherRule() async { await #expect(processExitsWith: .failure) { runGuardCase("other-rule-update", "set") } }

    @Test func valueInsideWithoutUpdateInTheRule() async { await #expect(processExitsWith: .failure) { runGuardCase("without-update", "value") } }
    @Test func hasValueInsideWithoutUpdateInTheRule() async { await #expect(processExitsWith: .failure) { runGuardCase("without-update", "has") } }
    @Test func setInsideWithoutUpdateInTheRule() async { await #expect(processExitsWith: .failure) { runGuardCase("without-update", "set") } }

    // MARK: Native and engine do not stop (controls, green)

    @Test func theRulesOwnContextAndAFreshContextWorkInsideTheEvaluation() async {
        await #expect(processExitsWith: .success) { runGuardCase("own", "value") }
        await #expect(processExitsWith: .success) { runGuardCase("own", "has") }
        await #expect(processExitsWith: .success) { runGuardCase("own-fresh", "value") }
        await #expect(processExitsWith: .success) { runGuardCase("own-fresh", "has") }
        await #expect(processExitsWith: .success) { runGuardCase("own-update", "value") }
        await #expect(processExitsWith: .success) { runGuardCase("own-update", "has") }
    }

    @Test func settingThroughTheRulesOwnContextWorks() async {
        await #expect(processExitsWith: .success) { runGuardCase("own", "set") }
    }

    @Test func creatingAContextAndRunningUpdateWithoutTouchingItsPropertiesWorks() async {
        await #expect(processExitsWith: .success) { runGuardCase("idle-update", "none") }
        await #expect(processExitsWith: .success) { runGuardCase("outside", "none") }
    }

    @Test func aRuleThatIsEvaluatingDoesNotStopHasValueNorSetEvenForAnotherAttributesContext() async {
        await #expect(processExitsWith: .success) { runGuardCase("other-rule", "has") }
        await #expect(processExitsWith: .success) { runGuardCase("other-rule", "set") }
    }
}

/// Runs one cell of the matrix. Exits normally when nothing stops the program.
private func runGuardCase(_ context: String, _ op: String) {
    let graph = Graph()
    let input = graph.makeInput(1)
    let target = graph.makeStatefulRule { (c: inout RuleContext<Int>) in _ = input.value; c.value = 7 }
    _ = graph.value(of: target)
    func touch(_ c: RuleContext<Int>) {
        switch op {
        case "value": _ = c.value
        case "has": _ = c.hasValue
        case "set": c.value = 99
        default: break
        }
    }
    switch context {
    case "outside":
        touch(RuleContext(attribute: target))
    case "idle-update":
        let c = RuleContext(attribute: target)
        c.update { touch(c) }
    case "other-rule":
        let other = graph.makeRule { () -> Int in touch(RuleContext(attribute: target)); return 1 }
        _ = graph.value(of: other)
    case "other-rule-update":
        let other = graph.makeRule { () -> Int in
            let c = RuleContext(attribute: target)
            c.update { touch(c) }
            return 1
        }
        _ = graph.value(of: other)
    default:
        var runs = 0
        let rule = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            runs += 1
            _ = input.value
            if runs == 1 { c.value = 1; return }
            switch context {
            case "own": touch(c)
            case "own-fresh": touch(RuleContext(attribute: c.attribute))
            case "own-update":
                let fresh = RuleContext(attribute: c.attribute)
                fresh.update { touch(fresh) }
            case "without-update": Graph.withoutUpdate { touch(c) }
            default: break
            }
        }
        _ = graph.value(of: rule)
        graph.setValue(2, for: input)
        _ = graph.value(of: rule)
    }
}
