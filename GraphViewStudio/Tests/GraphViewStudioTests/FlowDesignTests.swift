import AppKit
import XCTest
@testable import GraphViewStudio

/// Designing in the Flow view: screens, events and links that are planned rather than written. They live apart from
/// the map, per project, so generating the map again keeps them; they never touch the sources.
@MainActor
final class FlowDesignTests: XCTestCase {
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

    func testPlannedItemsJoinTheFlowWithoutChangingWhatIsReal() throws {
        let map = try makeMap()
        let real = UserFlow.build(map)
        let home = try XCTUnwrap(real.screens.first { $0.name == "HomeScreen" })
        var design = FlowDesign()
        let profile = design.addScreen(named: "ProfileScreen")
        let edit = design.addEvent(to: profile, title: "Button \"Edit\"", kind: "Button")
        let open = design.addEvent(to: home.id, title: "Button \"Profile\"", kind: "Button")
        design.addLink(from: open, to: profile)
        design.addLink(from: edit, to: home.id)
        // A link to something that no longer exists is left out, not drawn.
        design.addLink(from: "missing", to: profile)

        let flow = real.applying(design)
        XCTAssertEqual(flow.screens.map(\.name), ["LoginScreen", "HomeScreen", "ProfileScreen"])
        let planned = try XCTUnwrap(flow.screen(profile))
        XCTAssertTrue(planned.isPlanned)
        XCTAssertEqual(planned.events.map(\.title), ["Button \"Edit\""])
        XCTAssertEqual(flow.screen(home.id)?.events.map(\.title), ["onAppear", "Button \"Profile\""], "A planned event can go on a real screen")
        XCTAssertEqual(flow.event(open)?.isPlanned, true)
        XCTAssertFalse(try XCTUnwrap(flow.screen(home.id)?.events.first).isPlanned)
        let links = flow.transitions.filter { $0.link != nil }
        XCTAssertEqual(links.map { "\(flow.event($0.event)!.title) -> \(flow.screen($0.to)!.name)\($0.isBack ? " (back)" : "")" },
                       ["Button \"Profile\" -> ProfileScreen", "Button \"Edit\" -> HomeScreen (back)"])
        XCTAssertEqual(flow.layers[profile], 2, "Planned screens take their column from the links")
        XCTAssertEqual(real.screens.count, 2, "The real flow is unchanged")
    }

    func testEditingTheDesign() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Profile")
        let other = design.addScreen(named: "Profile")
        XCTAssertEqual(design.screens.map(\.name), ["Profile", "Profile 2"], "New names are unique")
        let event = design.addEvent(to: screen, title: "Button", kind: "Button")
        let link = design.addLink(from: event, to: other)
        XCTAssertNil(design.addLink(from: event, to: other), "The same link once")
        design.rename(screen, to: "  Account ")
        design.rename(event, to: "Button \"Save\"")
        design.setKind(event, "onTapGesture")
        XCTAssertEqual(design.screens.first?.name, "Account")
        XCTAssertEqual(design.events.first?.title, "Button \"Save\"")
        XCTAssertEqual(design.events.first?.kind, "onTapGesture")
        design.rename(screen, to: "   ")
        XCTAssertEqual(design.screens.first?.name, "Account", "A blank name is ignored")

        // Removing a screen removes its events and their actions; an action that led to it stays, with no target.
        design.remove(try XCTUnwrap(link))
        XCTAssertTrue(design.nodes.isEmpty)
        design.addLink(from: event, to: other)
        design.remove(other)
        XCTAssertEqual(design.nodes.map(\.action), [.openPage(target: nil, style: .push)])
        design.remove(screen)
        XCTAssertTrue(design.screens.isEmpty && design.events.isEmpty && design.nodes.isEmpty)

        // It round-trips through JSON.
        var saved = FlowDesign()
        let a = saved.addScreen(named: "A")
        saved.addLink(from: saved.addEvent(to: a, title: "Tap", kind: "onTapGesture"), to: a)
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(saved)), saved)
    }

    private func makeStudio(_ defaults: UserDefaults) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = defaults
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        try controller.loadProjectMap(try makeMap())
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    func testDesigningFromTheBarAndTheDetails() throws {
        let defaults = UserDefaults(suiteName: "FlowDesignTests-\(UUID().uuidString)")!
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow

        // The bar adds a screen and selects it; the details let you name it.
        flowView.addScreen()
        let screen = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        XCTAssertEqual(flowView.documentView.selectedID, screen.id)
        XCTAssertNotNil(flowView.documentView.cardFrame(of: screen.id))
        XCTAssertTrue(controller.inspectorText.contains("PLANNED SCREEN"), controller.inspectorText)
        let name = try XCTUnwrap(controller.inspectorField(identifier: "flow.name"))
        name.stringValue = "ProfileScreen"
        name.sendAction(name.action, to: name.target)
        XCTAssertEqual(flowView.flow.screen(screen.id)?.name, "ProfileScreen")

        // Add an event on a real screen and an action that opens the planned one.
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        flowView.select(home.id)
        controller.showFlowDetails(home.id)
        let addTrigger = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addTrigger"))
        addTrigger.selectItem(withTitle: "Button")
        addTrigger.sendAction(addTrigger.action, to: addTrigger.target)
        let event = try XCTUnwrap(flowView.flow.screen(home.id)?.events.first { $0.isPlanned })
        XCTAssertEqual(flowView.documentView.selectedID, event.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED EVENT"), controller.inspectorText)
        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction"))
        add.selectItem(withTitle: "Open Page")
        add.sendAction(add.action, to: add.target)
        let action = try XCTUnwrap(flowView.flow.event(event.id)?.steps.first?.id)
        let target = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(action).target"))
        target.selectItem(withTitle: "ProfileScreen")
        target.sendAction(target.action, to: target.target)
        XCTAssertTrue(flowView.flow.transitions.contains { $0.event == event.id && $0.to == screen.id && $0.link == action })
        let kind = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.kind"))
        kind.selectItem(withTitle: "onTapGesture")
        kind.sendAction(kind.action, to: kind.target)
        XCTAssertEqual(flowView.flow.event(event.id)?.kind, "onTapGesture")
        XCTAssertTrue(try XCTUnwrap(flowView.flow.transitions.first { $0.event == event.id }).isNavigation)

        // It is kept for the project: a new window and a regenerated map still have it.
        let (again, _) = try makeStudio(defaults)
        XCTAssertEqual(again.userFlow.flow.screens.filter(\.isPlanned).map(\.name), ["ProfileScreen"])
        try again.loadProjectMap(try makeMap(source + "\nstruct Extra {}\n"))
        XCTAssertEqual(again.userFlow.flow.transitions.filter { $0.link != nil }.count, 1)

        // Real items cannot be renamed or deleted; planned ones can.
        controller.showFlowDetails(home.id)
        XCTAssertNil(controller.inspectorField(identifier: "flow.name"))
        XCTAssertNil(controller.inspectorButton(titled: "Delete"))
        flowView.select(screen.id)
        controller.showFlowDetails(screen.id)
        try XCTUnwrap(controller.inspectorButton(titled: "Delete")).performClick(nil)
        XCTAssertNil(flowView.flow.screen(screen.id))
        XCTAssertFalse(flowView.flow.transitions.contains { $0.link != nil }, "Its links go with it")
        XCTAssertNotNil(flowView.flow.event(event.id), "The event on the real screen stays")
    }

    func testDraggingFromAnEventsPortToACardLinksThem() throws {
        let defaults = UserDefaults(suiteName: "FlowDesignTests-\(UUID().uuidString)")!
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        flowView.addScreen()
        let planned = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first { $0.title == "onAppear" })
        let homeCard = try XCTUnwrap(document.cardFrame(of: home.id))
        let port = try XCTUnwrap(document.portFrame(of: appear.id))
        XCTAssertEqual(port.midX, homeCard.maxX, accuracy: 0.5, "Every event has a port on its card's right edge")

        // A drop on empty space links nothing and moves nothing.
        let start = document.convert(NSPoint(x: port.midX, y: port.midY), to: nil)
        document.beginPointer(atWindow: start)
        document.movePointer(toWindow: NSPoint(x: start.x + 60, y: start.y + 400))
        XCTAssertNotNil(document.pendingLink, "The link follows the pointer while it is dragged")
        document.endPointer(atWindow: NSPoint(x: start.x + 60, y: start.y + 400))
        XCTAssertNil(document.pendingLink)
        XCTAssertFalse(flowView.flow.transitions.contains { $0.link != nil })
        XCTAssertEqual(document.cardFrame(of: home.id), homeCard, "Dragging from a port does not move the card")

        // A drop on a card links the event to that screen, and it is kept.
        let target = try XCTUnwrap(document.cardFrame(of: planned.id))
        let drop = document.convert(NSPoint(x: target.midX, y: target.midY), to: nil)
        // The view may have scrolled to follow the first drag: find the port again.
        let portNow = document.convert(NSPoint(x: port.midX, y: port.midY), to: nil)
        document.beginPointer(atWindow: portNow)
        document.movePointer(toWindow: drop)
        XCTAssertEqual(document.pendingLink?.target, planned.id)
        document.endPointer(atWindow: drop)
        let link = try XCTUnwrap(flowView.flow.transitions.first { $0.link != nil })
        XCTAssertEqual(link.event, appear.id)
        XCTAssertEqual(link.to, planned.id)
        let (again, _) = try makeStudio(defaults)
        XCTAssertEqual(again.userFlow.flow.transitions.filter { $0.link != nil }.count, 1)
    }

    func testDeleteRemovesTheSelectedPlannedItemOnly() throws {
        let (controller, window) = try makeStudio(UserDefaults(suiteName: "FlowDesignTests-\(UUID().uuidString)")!)
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let event = try XCTUnwrap(flowView.addEvent(to: home.id))
        func pressDelete() throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                                                     charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51))
            document.keyDown(with: key)
        }
        XCTAssertEqual(document.selectedID, event)
        try pressDelete()
        XCTAssertNil(flowView.flow.event(event))
        // A real screen stays.
        controller.showFlowDetails(home.id)
        try pressDelete()
        XCTAssertNotNil(flowView.flow.screen(home.id))
    }
}
