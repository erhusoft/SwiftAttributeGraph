import XCTest
@testable import GraphViewStudio

final class FlowInteractionEditingTests: XCTestCase {
    func testCopyPreservesBranchesAndMetadataWithFreshIDs() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Home")
        let event = design.addEvent(to: screen, title: "Load", kind: "Button")
        let root = design.add(.condition(expression: "ready"), into: .init(event: event))
        let child = design.add(.delay(seconds: 1), into: .init(event: event, parent: root, branch: .otherwise))
        design.rename(root, to: "Check state")
        design.setComment(root, "Ask about the error state")
        design.toggleDisabled(child)
        design.toggleCollapsed(FlowDesign.elseID(of: root))

        let copy = try XCTUnwrap(design.duplicate(root))
        let duplicate = try XCTUnwrap(design.node(copy))
        let copiedChild = try XCTUnwrap(design.children(of: .init(event: event, parent: copy, branch: .otherwise)).first)
        XCTAssertNotEqual(child, copiedChild.id)
        XCTAssertEqual(duplicate.presentation?.name, "Check state")
        XCTAssertEqual(duplicate.presentation?.comment, "Ask about the error state")
        XCTAssertEqual(duplicate.presentation?.secondaryCollapsed, true)
        XCTAssertEqual(copiedChild.presentation?.disabled, true)
        XCTAssertEqual(design.actions(of: event).map(\.id), [root, copy])
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design)), design)
    }

    func testCollapsedPlanRemainsAddressableAndDisabledPlanHasNoTransition() throws {
        var design = FlowDesign()
        let origin = design.addScreen(named: "Home")
        let destination = design.addScreen(named: "Tasks")
        let event = design.addEvent(to: origin, title: "Load", kind: "Button")
        let root = design.add(.condition(expression: "true"), into: .init(event: event))
        let page = design.add(.action(.openPage(target: destination, style: .push)), into: .init(event: event, parent: root))
        design.toggleCollapsed(root)
        var flow = UserFlow().applying(design)
        XCTAssertEqual(flow.event(event)?.visiblePlannedSteps.map(\.id), [root])
        XCTAssertNotNil(flow.step(page))
        XCTAssertEqual(flow.transitions.map(\.link), [page])
        design.toggleDisabled(root)
        flow = UserFlow().applying(design)
        XCTAssertEqual(flow.step(page)?.isDisabled, true)
        XCTAssertTrue(flow.transitions.isEmpty)
    }

    func testTriggerCopyDoesNotDuplicateSourceOrAllowMutatingSourcePresentation() throws {
        var design = FlowDesign()
        let event = design.addEvent(to: "screen", title: "Load", kind: "Button")
        let action = design.addAction(.showAlert(title: "Hi"), to: event)
        design.setComment(event, "Load tasks")
        let copy = try XCTUnwrap(design.duplicate(event))
        XCTAssertNotEqual(design.actions(of: copy).first?.id, action)
        XCTAssertEqual(design.events.last?.presentation?.comment, "Load tasks")
        design.toggleDisabled("imported")
        XCTAssertNil(design.duplicate("imported"))
        XCTAssertEqual(design.events.count, 2)
    }
}
