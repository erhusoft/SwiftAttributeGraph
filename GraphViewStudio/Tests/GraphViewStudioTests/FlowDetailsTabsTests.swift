import AppKit
import XCTest
@testable import GraphViewStudio

/// The Flow details in tabs: Info, Triggers (or Trigger for an event) and Actions, each listing what it holds with a
/// way to add more and edit it.
@MainActor
final class FlowDetailsTabsTests: XCTestCase {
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

    private func container(_ controller: GraphStudioViewController, _ tab: GraphStudioViewController.FlowDetailsTab) -> NSView? {
        controller.flowDetailsTabView(tab)
    }

    private func visibleTab(_ controller: GraphStudioViewController) -> GraphStudioViewController.FlowDetailsTab? {
        GraphStudioViewController.FlowDetailsTab.allCases.first { container(controller, $0)?.isHidden == false }
    }

    func testAScreensDetailsHaveInfoTriggersAndActions() throws {
        let (controller, _) = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        controller.selectFlowDetailsTab(.info)
        controller.showFlowDetails(home.id)
        XCTAssertEqual(controller.flowDetailsTabTitles, ["Info", "Triggers · \(home.events.count)", "Actions · 0"])
        XCTAssertEqual(visibleTab(controller), .info)
        XCTAssertTrue(controller.inspectorText.contains("REACHED FROM"), controller.inspectorText)

        // Each trigger is listed; a click on one opens it.
        controller.selectFlowDetailsTab(.triggers)
        XCTAssertEqual(visibleTab(controller), .triggers)
        for event in home.events {
            XCTAssertNotNil(controller.inspectorButton(identifier: "flow.trigger.\(event.id)"), event.title)
        }

        // Add a trigger from the tab: it is planned, selected, and its own Trigger tab shows.
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addTrigger") as? FlowMenuButton)
        XCTAssertTrue(add.choiceSections.flatMap(\.items).contains { $0.title == "onTapGesture" })
        add.selectItem(withTitle: "onTapGesture")
        add.sendAction(add.action, to: add.target)
        let planned = try XCTUnwrap(controller.userFlow.flow.screen(home.id)?.events.first { $0.isPlanned })
        XCTAssertEqual(planned.kind, "onTapGesture")
        XCTAssertEqual(controller.userFlow.documentView.selectedID, planned.id)
        XCTAssertEqual(controller.flowDetailsTabTitles, ["Info", "Trigger", "Actions · 0"])
        XCTAssertEqual(visibleTab(controller), .triggers)
        XCTAssertNotNil(controller.inspectorPopUp(identifier: "flow.kind"))
    }

    func testTheTabsAreASegmentedPickerWithASlidingThumb() throws {
        let (controller, window) = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        controller.showFlowDetails(home.id)
        let bar = try XCTUnwrap(controller.flowDetailsTabBar)
        XCTAssertEqual(bar.segmentCount, 3)
        controller.selectFlowDetailsTab(.actions)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(bar.selectedIndex, 2)
        let segment = bar.arrangedSubviews[2].frame
        XCTAssertEqual(bar.thumbFrame.midX, segment.midX, accuracy: 0.5, "The thumb sits under the selected segment")
        XCTAssertEqual(bar.visibleDividers, [0], "Only the divider away from the thumb shows")

        // A click on a segment selects its tab.
        try XCTUnwrap(bar.arrangedSubviews[1] as? NSButton).performClick(nil)
        XCTAssertEqual(bar.selectedIndex, 1)
        XCTAssertEqual(visibleTab(controller), .triggers)
        XCTAssertEqual(bar.visibleDividers, [])
    }

    func testTheScreensActionsTabAddsToAnyOfItsTriggers() throws {
        let (controller, _) = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first { $0.title == "onAppear" })
        controller.showFlowDetails(home.id)
        controller.selectFlowDetailsTab(.actions)
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction.event.\(appear.id)"))
        add.selectItem(withTitle: "Show Alert")
        add.sendAction(add.action, to: add.target)
        let step = try XCTUnwrap(controller.userFlow.flow.event(appear.id)?.steps.first { $0.isPlanned })
        XCTAssertEqual(controller.userFlow.design.action(step.id), .showAlert(title: "Alert"))
        XCTAssertEqual(controller.userFlow.documentView.selectedID, home.id, "The screen stays selected")
        XCTAssertEqual(visibleTab(controller), .actions)
        XCTAssertNotNil(controller.inspectorField(identifier: "flow.step.\(step.id).title"), "The action is edited in place")
        XCTAssertTrue(controller.flowDetailsTabTitles.contains("Actions · 1"))
    }

    func testTheTabIsKeptAndAStepOpensTheActions() throws {
        let (controller, _) = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        let event = try XCTUnwrap(controller.userFlow.addEvent(to: home.id, kind: "Button"))
        let other = try XCTUnwrap(controller.userFlow.addEvent(to: home.id, kind: "onAppear"))
        controller.showFlowDetails(event)
        controller.selectFlowDetailsTab(.info)
        controller.showFlowDetails(other)
        XCTAssertEqual(visibleTab(controller), .info, "The tab stays as the selection changes")
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction"))
        add.selectItem(withTitle: "Open Page")
        add.sendAction(add.action, to: add.target)
        let step = try XCTUnwrap(controller.userFlow.flow.event(other)?.steps.first?.id)
        controller.selectFlowDetailsTab(.info)
        controller.showFlowDetails(step)
        XCTAssertEqual(visibleTab(controller), .actions, "Selecting a step shows it among the actions")
    }
}
