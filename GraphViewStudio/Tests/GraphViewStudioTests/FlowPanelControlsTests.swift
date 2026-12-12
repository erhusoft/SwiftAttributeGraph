import AppKit
import XCTest
@testable import GraphViewStudio

/// The controls of the Flow details: menus that open a searchable list styled like Quick Add, dark rounded text
/// fields, switches and buttons, in place of the system's default look.
@MainActor
final class FlowPanelControlsTests: XCTestCase {
    private let source = """
    import SwiftUI

    struct LoginScreen: View {
        var body: some View {
            Button("Sign in") { Router.shared.setRoot(HomeScreen()) }
        }
    }

    struct HomeScreen: View {
        var body: some View {
            VStack {
                Text("Home").onAppear { }
                Button("Log out") { Router.shared.setRoot(LoginScreen()) }
            }
        }
    }

    final class Router {
        static let shared = Router()
        func setRoot(_ screen: Any) {}
    }
    """

    private func makeStudio() throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FlowPanelControlsTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": source], project: "App"))
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    /// A planned Button on HomeScreen holding an Open Sheet, with its details shown.
    private func makeEventWithSheet() throws -> (GraphStudioViewController, NSWindow, event: String, sheet: String) {
        let (controller, window) = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        let event = try XCTUnwrap(controller.userFlow.addEvent(to: home.id, kind: "Button"))
        controller.showFlowDetails(event)
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction"))
        add.selectItem(withTitle: "Open Sheet")
        add.sendAction(add.action, to: add.target)
        let sheet = try XCTUnwrap(controller.userFlow.flow.event(event)?.steps.first?.id)
        return (controller, window, event, sheet)
    }

    func testTheDetailsUseThePanelControls() throws {
        let (controller, _, _, sheet) = try makeEventWithSheet()
        XCTAssertTrue(controller.inspectorPopUp(identifier: "flow.kind") is FlowMenuButton)
        XCTAssertTrue(controller.inspectorPopUp(identifier: "flow.addAction") is FlowMenuButton)
        XCTAssertTrue(controller.inspectorPopUp(identifier: "flow.step.\(sheet).target") is FlowMenuButton)
        XCTAssertTrue(controller.inspectorPopUp(identifier: "flow.step.\(sheet).detent") is FlowMenuButton)
        XCTAssertTrue(controller.inspectorPopUp(identifier: "flow.step.\(sheet).add") == nil, "An action has no add menu")
        XCTAssertTrue(controller.inspectorButton(identifier: "flow.step.\(sheet).grabber") is FlowToggleButton)
        XCTAssertTrue(controller.inspectorField(identifier: "flow.name") is FlowTextField)
    }

    func testTheAddMenuListsGroupsLikeQuickAdd() throws {
        let (controller, _, _, _) = try makeEventWithSheet()
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction") as? FlowMenuButton)
        let sections = add.choiceSections
        XCTAssertEqual(sections.map(\.title), ["Navigation", "Other", "Logic"])
        XCTAssertEqual(sections.flatMap(\.items).map(\.title),
                       FlowAction.Kind.allCases.filter(\.isNavigation).map(\.title)
                           + FlowAction.Kind.allCases.filter { !$0.isNavigation }.map(\.title)
                           + FlowLogic.allCases.map(\.title))
        XCTAssertTrue(sections.flatMap(\.items).allSatisfy { $0.symbol != nil }, "Every choice has its icon")
        XCTAssertNil(add.checkedChoice, "A pull-down marks nothing")
        let kind = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.kind") as? FlowMenuButton)
        XCTAssertEqual(kind.checkedChoice?.title, "Button", "The current trigger is marked")
    }

    func testChoosingFromTheListChangesTheDesign() throws {
        let (controller, _, event, sheet) = try makeEventWithSheet()
        let detent = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).detent") as? FlowMenuButton)
        detent.showChoices()
        XCTAssertTrue(detent.isShowingChoices)
        let list = try XCTUnwrap(detent.choicesView)
        XCTAssertEqual(list.highlightedChoice?.title, "Medium", "The list opens on the current value")
        list.setQuery("lar")
        XCTAssertEqual(list.visibleChoices.map(\.title), ["Large", "Medium and large"])
        XCTAssertEqual(list.highlightedChoice?.title, "Large", "The first match is highlighted")
        list.chooseHighlighted()
        XCTAssertFalse(detent.isShowingChoices)
        guard case .openSheet(_, .large, _, _)? = controller.userFlow.design.action(sheet) else {
            return XCTFail("The detent should be large: \(String(describing: controller.userFlow.design.action(sheet)))")
        }

        // The add menu: search, move, add.
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction") as? FlowMenuButton)
        add.showChoices()
        let menu = try XCTUnwrap(add.choicesView)
        XCTAssertTrue(menu.hasSearchField, "A long list can be searched")
        menu.setQuery("sheet")
        XCTAssertEqual(menu.visibleChoices.map(\.title), ["Open Sheet", "Dismiss Sheet"])
        menu.handle(#selector(NSResponder.moveDown(_:)))
        menu.handle(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(controller.userFlow.flow.event(event)?.steps.count, 2)
        XCTAssertEqual(controller.userFlow.design.action(try XCTUnwrap(controller.userFlow.flow.event(event)?.steps.last?.id)), .dismissSheet)

        // Escape closes without changing anything.
        let again = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction") as? FlowMenuButton)
        again.showChoices()
        try XCTUnwrap(again.choicesView).handle(#selector(NSResponder.cancelOperation(_:)))
        XCTAssertFalse(again.isShowingChoices)
        XCTAssertEqual(controller.userFlow.flow.event(event)?.steps.count, 2)
    }

    func testShortListsHaveNoSearchField() throws {
        let (controller, _, _, sheet) = try makeEventWithSheet()
        let detent = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).detent") as? FlowMenuButton)
        detent.showChoices()
        XCTAssertFalse(try XCTUnwrap(detent.choicesView).hasSearchField)
        detent.closeChoices()
    }

    func testTheSwitchShowsItsState() throws {
        let (controller, _, _, sheet) = try makeEventWithSheet()
        let grabber = try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(sheet).grabber") as? FlowToggleButton)
        XCTAssertEqual(grabber.state, .on)
        XCTAssertNotNil(grabber.image)
        XCTAssertNotNil(grabber.alternateImage)
        XCTAssertNotEqual(FlowToggleButton.switchImage(on: true).tiffRepresentation, FlowToggleButton.switchImage(on: false).tiffRepresentation)
    }

    // MARK: Simulator and Tree

    /// Every view under `root`, walked with a stack.
    private func allViews(in root: NSView) -> [NSView] {
        var found: [NSView] = []
        var stack = [root]
        while let view = stack.popLast() {
            found.append(view)
            stack += view.subviews
        }
        return found
    }

    func testTheSimulatorUsesThePanelControls() throws {
        let (controller, _, _, _) = try makeEventWithSheet()
        let simulator = FlowSimulatorController(snapshot: { (controller.userFlow.design, controller.userFlow.flow) })
        let views = allViews(in: simulator.view)
        let menus = views.compactMap { $0 as? FlowMenuButton }
        XCTAssertEqual(menus.count, 2, "The start and the trigger menus")
        XCTAssertFalse(views.contains { type(of: $0) == NSPopUpButton.self }, "No system pop-up is left")
        XCTAssertEqual(views.filter { $0 is FlowTextField }.count, 2, "The X and Y fields")
        XCTAssertFalse(views.contains { type(of: $0) == NSButton.self }, "No system button is left")
        let start = try XCTUnwrap(menus.first { $0.accessibilityLabel() == "Simulation start screen" })
        XCTAssertEqual(start.checkedChoice?.title, "Project start")
        XCTAssertTrue(start.choiceSections.flatMap(\.items).contains { $0.title == "Start at HomeScreen" && $0.symbol != nil })
        let triggers = try XCTUnwrap(menus.first { $0.accessibilityLabel() == "Trigger to fire" })
        XCTAssertTrue(triggers.choiceSections.flatMap(\.items).allSatisfy { $0.symbol != nil }, "Each trigger shows its icon")
    }

    func testTheTreeTriggerMenuOpensTheList() throws {
        let (controller, _) = try makeStudio()
        controller.setViewMode(.tree)
        let tree = controller.flowTree
        let menu = try XCTUnwrap(tree.triggerMenuButton)
        XCTAssertGreaterThan(tree.triggerTitles.count, 1)
        XCTAssertEqual(menu.choiceSections.flatMap(\.items).count, tree.triggerTitles.count)
        XCTAssertTrue(menu.choiceSections.flatMap(\.items).allSatisfy { $0.symbol != nil })
        let views = allViews(in: tree)
        XCTAssertFalse(views.contains { type(of: $0) == NSButton.self }, "Expand and Collapse use the panel's buttons")
        menu.showChoices()
        let list = try XCTUnwrap(menu.choicesView)
        let second = try XCTUnwrap(list.visibleChoices.first { $0.menuIndex == 1 })
        menu.choose(second)
        XCTAssertEqual(tree.selectedTriggerTitle, tree.triggerTitles[1])
    }
}
