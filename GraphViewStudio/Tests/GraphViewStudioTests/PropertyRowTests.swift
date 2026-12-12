import AppKit
import XCTest
@testable import GraphViewStudio

/// The details as plain rows — a label at the left, its value at the right — and the bar over the Flow's selection.
@MainActor
final class PropertyRowTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for window in windows { window.orderOut(nil) }
        windows = []
    }

    private func makeStudio() throws -> GraphStudioViewController {
        let source = """
        import SwiftUI
        struct HomeScreen: View {
            var body: some View { Text("Home").onAppear { } }
        }
        struct LoginScreen: View {
            var body: some View { Button("Sign in") { show(HomeScreen()) } }
            func show(_ screen: Any) {}
        }
        """
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "PropertyRowTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        try controller.loadProjectMap(try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": source], project: "App"))
        controller.setViewMode(.flow)
        controller.setDetailsVisible(true, animated: false, persist: false)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    /// A planned Button on HomeScreen holding an Open Sheet, with its details shown.
    private func makeSheet() throws -> (GraphStudioViewController, home: String, event: String, sheet: String) {
        let controller = try makeStudio()
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" }).id
        let event = try XCTUnwrap(controller.userFlow.addEvent(to: home, kind: "Button"))
        let sheet = try XCTUnwrap(controller.userFlow.addAction(FlowAction.Kind.openSheet, to: event))
        controller.showFlowDetails(sheet)
        controller.view.layoutSubtreeIfNeeded()
        return (controller, home, event, sheet)
    }

    // MARK: Rows

    func testMenusAndSwitchesAreLabeledRowsAsWideAsTheirBlock() throws {
        let (controller, _, _, sheet) = try makeSheet()
        let target = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).target") as? FlowMenuButton)
        let detent = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).detent") as? FlowMenuButton)
        let grabber = try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(sheet).grabber") as? FlowToggleButton)
        XCTAssertEqual(target.rowTitle, "Screen")
        XCTAssertEqual(detent.rowTitle, "Detent")
        XCTAssertEqual(grabber.title, "Grabber")
        XCTAssertEqual(grabber.imagePosition, .imageTrailing, "The switch is at the right of its label")
        XCTAssertGreaterThan(target.frame.width, 150)
        XCTAssertEqual(target.alignmentRect(forFrame: target.frame).width, grabber.frame.width, accuracy: 1)
        XCTAssertEqual(target.alignmentRect(forFrame: target.frame).minX, grabber.frame.minX, accuracy: 1)
    }

    func testAFieldIsARowWithItsValueAtTheRight() throws {
        let (controller, _, event, _) = try makeSheet()
        controller.showFlowDetails(event)
        controller.view.layoutSubtreeIfNeeded()
        let field = try XCTUnwrap(controller.inspectorField(identifier: "flow.name") as? FlowTextField)
        let row = try XCTUnwrap(field.superview as? InspectorPropertyRow)
        XCTAssertEqual(row.title, "Name")
        XCTAssertEqual(field.alignment, .right)
        XCTAssertEqual(field.layer?.backgroundColor?.alpha ?? 0, 0, "No box until it is edited")
    }

    func testThePanelsActionsAndStatsHaveNoBoxes() throws {
        let (controller, home, _, _) = try makeSheet()
        controller.showFlowDetails(home)
        controller.selectFlowDetailsTab(.info)
        controller.view.layoutSubtreeIfNeeded()
        let start = try XCTUnwrap(controller.inspectorButton(identifier: "flow.startScreen"))
        XCTAssertEqual(start.layer?.backgroundColor?.alpha ?? 0, 0)
        XCTAssertEqual(start.layer?.borderWidth ?? 0, 0)
        let stats = InspectorStatsView([("3", "Events"), ("2", "Leads to")])
        XCTAssertEqual(stats.arrangedSubviews.compactMap { ($0 as? InspectorPropertyRow)?.title }, ["Events", "Leads to"])
    }

    func testTheGraphOptionsUseSwitches() {
        let options = GraphOptionsViewController(graph: ForceGraphView(frame: NSRect(x: 0, y: 0, width: 400, height: 400)))
        _ = options.view
        XCTAssertTrue(options.checkbox(titled: "Arrows") is FlowToggleButton)
    }

    // MARK: Selection bar

    func testTheBarFloatsOverTheSelectedCard() throws {
        let (controller, home, _, _) = try makeSheet()
        let flow = controller.userFlow
        flow.select(home)
        flow.layoutSubtreeIfNeeded()
        let bar = flow.selectionBar
        XCTAssertFalse(bar.isHidden)
        let card = flow.convert(try XCTUnwrap(flow.documentView.cardFrame(of: home)), from: flow.documentView)
        XCTAssertFalse(bar.frame.intersects(card), "Beside the card, not over it: \(bar.frame) \(card)")
        XCTAssertTrue(flow.bounds.contains(bar.frame))

        let before = bar.frame
        let clip = try XCTUnwrap(flow.documentView.enclosingScrollView?.contentView)
        flow.documentView.scroll(clipTo: NSPoint(x: clip.bounds.minX + 5, y: clip.bounds.minY - 10))
        XCTAssertNotEqual(bar.frame, before, "It follows the card")

        flow.documentView.scroll(clipTo: NSPoint(x: clip.bounds.minX, y: card.height + 3000))
        XCTAssertTrue(bar.isHidden, "Nothing to float over")
        flow.select(home)
        XCTAssertFalse(bar.isHidden || flow.documentView.selectedID == nil)
        flow.select(nil)
        XCTAssertTrue(bar.isHidden)
    }

    func testTheBarActsOnTheSelection() throws {
        let (controller, home, event, sheet) = try makeSheet()
        let flow = controller.userFlow
        let bar = flow.selectionBar
        flow.select(home)
        XCTAssertEqual(bar.tools, [.add, .start, .run, .more], "A screen of the code cannot be deleted")
        bar.button(.start)?.performClick(nil)
        XCTAssertEqual(flow.flow.startScreen, home)
        bar.button(.start)?.performClick(nil)
        XCTAssertNil(flow.flow.startScreen)
        bar.button(.add)?.performClick(nil)
        XCTAssertTrue(flow.isQuickAddShown)
        flow.closeQuickAdd()

        flow.select(sheet)
        XCTAssertEqual(bar.tools, [.add, .duplicate, .disable, .delete, .more])
        bar.button(.disable)?.performClick(nil)
        XCTAssertEqual(flow.flow.step(sheet)?.isDisabled, true)
        bar.button(.duplicate)?.performClick(nil)
        XCTAssertEqual(flow.flow.event(event)?.steps.count, 2)
        flow.select(sheet)
        bar.button(.delete)?.performClick(nil)
        XCTAssertNil(flow.flow.step(sheet))

        let code = try XCTUnwrap(flow.flow.screens.flatMap(\.events).first { !$0.isPlanned })
        flow.select(code.id)
        XCTAssertEqual(bar.tools, [.add, .more])
    }
}
