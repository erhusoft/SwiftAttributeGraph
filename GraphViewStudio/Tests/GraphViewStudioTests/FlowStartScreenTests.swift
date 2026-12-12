import AppKit
import XCTest
@testable import GraphViewStudio

/// The start screen: any screen, real or planned, that the design says the app starts at. The App start node points
/// at it, it leads the columns, and it is set from the details or a card's context menu.
@MainActor
final class FlowStartScreenTests: XCTestCase {
    private let source = """
    import SwiftUI

    struct LoginScreen: View {
        var body: some View {
            Button("Sign in") { Router.shared.setRoot(HomeScreen()) }
        }
    }

    struct HomeScreen: View {
        var body: some View { Text("Home").onAppear { } }
    }

    final class Router {
        static let shared = Router()
        func setRoot(_ screen: Any) {}
    }
    """

    private func makeMap(_ text: String? = nil) throws -> ProjectMap {
        try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": text ?? source], project: "App")
    }

    private func makeStudio(_ defaults: UserDefaults) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = defaults
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(try makeMap())
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "FlowStartScreenTests-\(UUID().uuidString)")! }

    // MARK: Design

    func testSettingClearingAndDecodingTheStartScreen() throws {
        var design = FlowDesign()
        let welcome = design.addScreen(named: "Welcome")
        XCTAssertNil(design.startScreen)
        design.setStartScreen(welcome)
        XCTAssertEqual(design.startScreen, welcome)
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design)), design)
        design.setStartScreen(nil)
        XCTAssertNil(design.startScreen)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(design), as: UTF8.self).contains("startScreen"),
                       "No start screen writes no key, as older designs did")

        // Removing a planned start screen clears it; removing another screen does not.
        design.setStartScreen(welcome)
        let other = design.addScreen(named: "Other")
        design.remove(other)
        XCTAssertEqual(design.startScreen, welcome)
        design.remove(welcome)
        XCTAssertNil(design.startScreen)

        // A design saved before start screens existed decodes with none.
        let old = #"{"screens":[{"id":"design:screen:1","name":"A"}],"events":[{"id":"design:event:1","screen":"design:screen:1","title":"Tap","kind":"Button"}],"nodes":[]}"#
        let decoded = try JSONDecoder().decode(FlowDesign.self, from: Data(old.utf8))
        XCTAssertNil(decoded.startScreen)
        XCTAssertEqual(decoded.screens.map(\.name), ["A"])
    }

    func testTheStartScreenLeadsTheColumns() throws {
        let real = UserFlow.build(try makeMap())
        let login = try XCTUnwrap(real.screens.first { $0.name == "LoginScreen" })
        let home = try XCTUnwrap(real.screens.first { $0.name == "HomeScreen" })
        XCTAssertNil(UserFlowLayout.layout(real).launch, "No entry point and no start screen: no App start node")

        // A real screen that something leads to: it moves to the first column.
        var design = FlowDesign()
        design.setStartScreen(home.id)
        var flow = real.applying(design)
        XCTAssertEqual(flow.startScreen, home.id)
        XCTAssertEqual(flow.layers[home.id], 0)
        XCTAssertEqual(flow.screens.first?.id, home.id, "It is the first root")
        var layout = UserFlowLayout.layout(flow)
        let node = try XCTUnwrap(layout.launch, "The App start node shows for a start screen")
        let card = try XCTUnwrap(layout.cards[home.id])
        XCTAssertLessThan(node.maxX, card.minX)
        XCTAssertEqual(node.midY, card.minY + 26, accuracy: 0.5, "Level with the start screen")
        XCTAssertEqual(flow.launches, [], "The code's launches are not changed")
        _ = login

        // A planned screen that leads to Login: it comes first, Login and Home after it.
        let welcome = design.addScreen(named: "WelcomeScreen")
        let start = design.addEvent(to: welcome, title: "Button \"Start\"", kind: "Button")
        design.addLink(from: start, to: login.id)
        design.setStartScreen(welcome)
        flow = real.applying(design)
        XCTAssertEqual(flow.screens.map { "\($0.name)@\(flow.layers[$0.id] ?? -1)" },
                       ["WelcomeScreen@0", "LoginScreen@1", "HomeScreen@2"])
        layout = UserFlowLayout.layout(flow)
        XCTAssertLessThan(try XCTUnwrap(layout.launch).maxX, try XCTUnwrap(layout.cards[welcome]).minX)

        // A start screen that is no longer there is not drawn.
        design.setStartScreen("Sources/App/Screens/Screens.swift#struct:Gone")
        flow = real.applying(design)
        XCTAssertNil(flow.startScreen)
        XCTAssertNil(UserFlowLayout.layout(flow).launch)
    }

    func testAStartScreenTheCodeAlreadyLaunchesIsNotDoubled() throws {
        let launch = source + """

        final class TaskFlowApp {
            func launch() { Router.shared.setRoot(LoginScreen()) }
        }
        """
        let real = UserFlow.build(try makeMap(launch))
        let login = try XCTUnwrap(real.screens.first { $0.name == "LoginScreen" })
        XCTAssertEqual(real.launches.map(\.to), [login.id])
        var design = FlowDesign()
        design.setStartScreen(login.id)
        let flow = real.applying(design)
        XCTAssertEqual(flow.launches.map(\.to), [login.id], "The real launch stays, marked as the chosen one")
        XCTAssertEqual(flow.startScreen, login.id)
        let view = UserFlowDocumentView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.setFlow(flow)
        XCTAssertEqual(view.startArrows.map(\.to), [login.id], "One arrow: the code's, chosen")
        XCTAssertEqual(view.startArrows.first?.isPlanned, false)
        XCTAssertNotNil(view.startBadgeFrame)

        let home = try XCTUnwrap(real.screens.first { $0.name == "HomeScreen" })
        design.setStartScreen(home.id)
        view.setFlow(real.applying(design))
        XCTAssertEqual(view.startArrows.map(\.to), [login.id, home.id], "The code's launch and the planned start both show")
        XCTAssertEqual(view.startArrows.map(\.isPlanned), [false, true])
        let image = NSImage(size: NSSize(width: 64, height: 64))
        image.lockFocus()
        view.draw(view.bounds)
        image.unlockFocus()
    }

    // MARK: Studio

    func testTheDetailsSetAndClearTheStartScreenAndItIsKept() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        XCTAssertFalse(flowView.summaryText.contains("start"), flowView.summaryText)

        controller.showFlowDetails(home.id)
        let button = try XCTUnwrap(controller.inspectorButton(identifier: "flow.startScreen"))
        XCTAssertEqual(button.title, "Set as start screen")
        button.performClick(nil)
        XCTAssertEqual(flowView.design.startScreen, home.id)
        XCTAssertEqual(flowView.flow.layers[home.id], 0)
        XCTAssertEqual(flowView.documentView.selectedID, home.id, "The selection stays")
        XCTAssertTrue(controller.inspectorText.contains("Start screen"), controller.inspectorText)
        XCTAssertEqual(controller.inspectorButton(identifier: "flow.startScreen")?.title, "Clear start screen")
        XCTAssertTrue(flowView.summaryText.contains("starts at HomeScreen"), flowView.summaryText)
        XCTAssertNotNil(flowView.documentView.startBadgeFrame)

        // Kept for the project.
        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.design.startScreen, home.id)
        XCTAssertEqual(reopened.userFlow.flow.screens.first?.id, home.id)

        try XCTUnwrap(controller.inspectorButton(identifier: "flow.startScreen")).performClick(nil)
        XCTAssertNil(flowView.design.startScreen)
        XCTAssertFalse(flowView.summaryText.contains("start"), flowView.summaryText)
        XCTAssertNil(flowView.documentView.startBadgeFrame)
        let (cleared, _) = try makeStudio(defaults)
        XCTAssertNil(cleared.userFlow.design.startScreen)
    }

    func testACardsContextMenuSetsTheStartAddsATriggerAndDeletes() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        func titles(_ menu: NSMenu?) -> [String] { menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? [] }
        func perform(_ menu: NSMenu?, _ title: String) throws {
            let menu = try XCTUnwrap(menu)
            menu.performActionForItem(at: try XCTUnwrap(menu.items.firstIndex { $0.title == title }, title))
        }

        // A real screen: no Delete.
        let real = flowView.contextMenu(for: home.id)
        XCTAssertEqual(titles(real), ["Set as start screen", "Add trigger…", "Save as prefab…"])
        try perform(real, "Set as start screen")
        XCTAssertEqual(flowView.design.startScreen, home.id)
        XCTAssertEqual(titles(flowView.contextMenu(for: home.id)).first, "Clear start screen")

        // A planned screen: Delete too; deleting the start clears it.
        flowView.addScreen()
        let planned = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        let menu = flowView.contextMenu(for: planned.id)
        XCTAssertEqual(titles(menu), ["Set as start screen", "Add trigger…", "Save as prefab…", "Delete"])
        try perform(menu, "Set as start screen")
        XCTAssertEqual(flowView.design.startScreen, planned.id)
        XCTAssertEqual(flowView.flow.layers[planned.id], 0)

        // Add trigger… opens Quick Add on that card.
        document.selectedID = nil
        try perform(flowView.contextMenu(for: planned.id), "Add trigger…")
        XCTAssertEqual(document.selectedID, planned.id)
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(flowView.quickAddMenu.placeholder, "Add to \(planned.name)…")
        flowView.closeQuickAdd()

        try perform(flowView.contextMenu(for: planned.id), "Delete")
        XCTAssertNil(flowView.flow.screen(planned.id))
        XCTAssertNil(flowView.design.startScreen, "Deleting the start screen clears it")

        // A right-click on a card selects it and opens its menu; on empty canvas there is none.
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        XCTAssertEqual(titles(document.contextMenu(at: NSPoint(x: card.midX, y: card.minY + 20))).first, "Set as start screen")
        XCTAssertEqual(document.selectedID, home.id)
        XCTAssertNil(document.contextMenu(at: NSPoint(x: document.contentFrame.maxX + 300, y: document.contentFrame.minY)))
    }
}
