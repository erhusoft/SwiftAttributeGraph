import AppKit
import XCTest
@testable import GraphViewStudio

/// The user flow: the app's screens (types that are SwiftUI views or view controllers) and the transitions between
/// them, each from the event that starts it, directly (`NavigationLink`, `.sheet`, `Button { push(Detail()) }`) or
/// through the calls it makes (a button that calls a coordinator that builds the next screen).
@MainActor
final class UserFlowTests: XCTestCase {
    private let source = """
    import SwiftUI

    struct LoginScreen: View {
        var body: some View {
            Button("Sign in") { LoginModel().submit() }
        }
    }

    struct HomeScreen: View {
        @State var showSettings = false
        var body: some View {
            VStack {
                NavigationLink(destination: DetailScreen(id: 1)) { Text("Open") }
                NavigationLink { DetailScreen(id: 2) } label: { Text("Next") }
                NavigationLink(value: 3) { Text("By value") }
                Row()
                Button("Settings") { showSettings = true }
            }
            .sheet(isPresented: $showSettings) { SettingsScreen() }
            .navigationDestination(for: Int.self) { id in DetailScreen(id: id) }
        }
    }

    struct DetailScreen: View {
        let id: Int
        var body: some View { Text("Detail").onAppear { load() } }
        func load() {}
    }

    struct SettingsScreen: View {
        var body: some View {
            Button("Sign out") { Coordinator.shared.showLogin() }
        }
    }

    struct Row: View { var body: some View { Text("Row") } }

    final class LoginModel {
        func submit() { if check() { Coordinator.shared.showHome() } }
        func check() -> Bool { true }
    }

    final class Coordinator {
        static let shared = Coordinator()
        func showHome() { Router.shared.setRoot(HomeScreen()) }
        func showLogin() { Router.shared.setRoot(LoginScreen()) }
    }

    final class Router {
        static let shared = Router()
        func setRoot(_ screen: Any) {}
    }
    """

    private func makeMap() throws -> ProjectMap {
        try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": source], project: "App")
    }

    func testScannerRecordsNavigationAsEvents() throws {
        let declarations = try SwiftDeclarationScanner.scan(source: source, path: "Screens.swift")
        let home = declarations.filter { $0.kind == .event && $0.container == "HomeScreen" }
        XCTAssertEqual(home.map(\.name), ["NavigationLink", "NavigationLink", "Button \"Settings\"", "sheet", "navigationDestination"])
        // Building a screen is a call to its initializer.
        let built = { (event: SwiftDeclaration) in event.callSites.map { "\($0.base) \($0.name)" } }
        XCTAssertEqual(built(home[0]), ["type(\"DetailScreen\") init"], "destination: is the link's destination")
        XCTAssertEqual(built(home[1]), ["type(\"DetailScreen\") init"], "The trailing closure is the destination when label: follows")
        XCTAssertEqual(built(home[3]), ["type(\"SettingsScreen\") init"])
        XCTAssertEqual(built(home[4]), ["type(\"DetailScreen\") init"])
        XCTAssertTrue(SwiftDeclaration.navigationEvents.isSuperset(of: ["NavigationLink", "sheet", "fullScreenCover", "popover", "navigationDestination"]))
    }

    func testFlowHasTheScreensAndWhatLeadsFromOneToAnother() throws {
        let flow = UserFlow.build(try makeMap())
        XCTAssertEqual(flow.screens.map(\.name), ["LoginScreen", "HomeScreen", "DetailScreen", "SettingsScreen"],
                       "Row is a component: nothing navigates to it and it has no events")
        XCTAssertEqual(flow.entryScreens.map(\.name), ["LoginScreen"], "The one screen no other screen leads to... except back")
        XCTAssertEqual(flow.screens.map { flow.layers[$0.id] }, [0, 1, 2, 2])
        let home = try XCTUnwrap(flow.screens.first { $0.name == "HomeScreen" })
        XCTAssertEqual(home.events.map(\.title), ["NavigationLink", "NavigationLink", "Button \"Settings\"", "sheet", "navigationDestination"])
        XCTAssertEqual(home.module, "Screens")

        func transitions(from screen: String) -> [String] {
            flow.transitions.filter { flow.screen($0.from)?.name == screen }.map { transition in
                let event = flow.event(transition.event)?.title ?? "?"
                let via = transition.via.isEmpty ? "" : " via " + transition.via.joined(separator: " > ")
                return "\(event) -> \(flow.screen(transition.to)?.name ?? "?")\(via)\(transition.isBack ? " (back)" : "")"
            }
        }
        XCTAssertEqual(transitions(from: "LoginScreen"), ["Button \"Sign in\" -> HomeScreen via LoginModel.submit > Coordinator.showHome"])
        XCTAssertEqual(transitions(from: "HomeScreen"), ["NavigationLink -> DetailScreen", "NavigationLink -> DetailScreen",
                                                         "sheet -> SettingsScreen", "navigationDestination -> DetailScreen"],
                       "Setting a flag is not a transition: the sheet is")
        XCTAssertEqual(transitions(from: "SettingsScreen"), ["Button \"Sign out\" -> LoginScreen via Coordinator.showLogin (back)"])
        XCTAssertEqual(transitions(from: "DetailScreen"), [])
        let sheet = try XCTUnwrap(flow.transitions.first { flow.event($0.event)?.title == "sheet" })
        XCTAssertTrue(sheet.isNavigation)
        XCTAssertFalse(try XCTUnwrap(flow.transitions.first { flow.event($0.event)?.title == "Button \"Sign in\"" }).isNavigation)
    }

    func testTheAppStartLeadsToTheFirstScreensAndLoopsBecomeWaysBack() throws {
        let launch = source + """

        final class TaskFlowApp {
            func launch() { Coordinator.shared.start() }
        }
        extension Coordinator {
            func start() { if signedIn() { showHome() } else { showLogin() } }
            func signedIn() -> Bool { false }
        }
        """
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": launch], project: "App")
        let flow = UserFlow.build(map)
        XCTAssertEqual(flow.launches.map { "\(flow.screen($0.to)?.name ?? "?") via \($0.via.joined(separator: " > "))" },
                       ["HomeScreen via Coordinator.start > Coordinator.showHome", "LoginScreen via Coordinator.start > Coordinator.showLogin"])
        XCTAssertEqual(flow.launches.first?.entry, "TaskFlowApp.launch")
        // Login leads to Home, so it comes first even though the app can start at either.
        XCTAssertEqual(flow.screens.map { "\($0.name)@\(flow.layers[$0.id] ?? -1)" },
                       ["LoginScreen@0", "HomeScreen@1", "DetailScreen@2", "SettingsScreen@2"])
        XCTAssertEqual(flow.transitions.filter(\.isBack).compactMap { flow.event($0.event)?.title }, ["Button \"Sign out\""])
        let layout = UserFlowLayout.layout(flow)
        let start = try XCTUnwrap(layout.launch)
        for screen in flow.screens { XCTAssertLessThan(start.maxX, layout.cards[screen.id]!.minX) }
    }

    func testLayoutPutsEachLayerInAColumnWithoutOverlap() throws {
        let flow = UserFlow.build(try makeMap())
        let layout = UserFlowLayout.layout(flow)
        let frames = flow.screens.map { layout.cards[$0.id]! }
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { XCTAssertFalse(frame.intersects(other)) }
        }
        for transition in flow.transitions where !transition.isBack {
            XCTAssertLessThan(layout.cards[transition.from]!.maxX, layout.cards[transition.to]!.minX)
        }
        // Every event has a row inside its card.
        for screen in flow.screens {
            for event in screen.events {
                let row = try XCTUnwrap(layout.events[event.id])
                XCTAssertTrue(layout.cards[screen.id]!.contains(row))
            }
        }
        XCTAssertTrue(NSRect(origin: .zero, size: layout.size).contains(frames.reduce(frames[0]) { $0.union($1) }))
    }

    func testALongChainOfScreensLaysOutWithoutRecursion() {
        var flow = UserFlow()
        for index in 0..<2000 {
            flow.screens.append(UserFlow.Screen(id: "s\(index)", name: "S\(index)", module: nil,
                                                events: [UserFlow.Event(id: "e\(index)", title: "Next", kind: "Button", line: 1)]))
            if index > 0 {
                flow.transitions.append(UserFlow.Transition(from: "s\(index - 1)", event: "e\(index - 1)", to: "s\(index)", via: [],
                                                            isNavigation: false, isBack: false))
            }
        }
        flow.assignLayers()
        XCTAssertEqual(flow.layers["s1999"], 1999)
        let layout = UserFlowLayout.layout(flow)
        XCTAssertEqual(layout.cards.count, 2000)
    }

    func testFlowViewSelectsScreensAndOpensEventsInTree() throws {
        XCTAssertTrue(StudioViewMode.offered.contains(.flow))
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "UserFlowTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        let map = try makeMap()
        try controller.loadProjectMap(map)
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertFalse(controller.userFlow.isHidden)
        XCTAssertTrue(controller.flowTree.isHidden)
        XCTAssertEqual(controller.userFlow.flow.screens.count, 4)

        let view = controller.userFlow.documentView
        let home = try XCTUnwrap(controller.userFlow.flow.screens.first { $0.name == "HomeScreen" })
        let card = try XCTUnwrap(view.cardFrame(of: home.id))
        view.click(at: NSPoint(x: card.midX, y: card.minY + 12))
        XCTAssertEqual(controller.canvas.selectedNodeID, home.id, "A screen's card selects its type")
        XCTAssertEqual(view.selectedID, home.id)

        // Double-clicking an event opens it in Tree, rooted at the event.
        let sheet = try XCTUnwrap(home.events.first { $0.title == "sheet" })
        let row = try XCTUnwrap(view.eventFrame(of: sheet.id))
        view.click(at: NSPoint(x: row.midX, y: row.midY))
        XCTAssertEqual(controller.canvas.selectedNodeID, sheet.id)
        view.click(at: NSPoint(x: row.midX, y: row.midY), count: 2)
        XCTAssertEqual(controller.viewMode, .tree)
        XCTAssertEqual(controller.flowTree.model.rootID, sheet.id)

        controller.setViewMode(.flow)
        controller.zoomOut()
        XCTAssertEqual(controller.userFlow.zoom, 1 / 1.18, accuracy: 0.001)
        XCTAssertEqual(controller.zoomTitle, "\(Int((100 / 1.18).rounded()))%")
    }

    /// A Flow view in a window, showing the test map, storing card positions in its own defaults.
    private func makeFlowView(width: CGFloat = 1400, height: CGFloat = 900,
                              defaults: UserDefaults? = nil) throws -> (UserFlowView, NSWindow, UserDefaults) {
        let store = defaults ?? UserDefaults(suiteName: "UserFlowTests-\(UUID().uuidString)")!
        let view = UserFlowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        view.preferences = { store }
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.setMap(try makeMap())
        view.layoutSubtreeIfNeeded()
        return (view, window, store)
    }

    private func clip(_ view: UserFlowView) -> NSRect { view.documentView.enclosingScrollView!.contentView.bounds }

    func testTheCanvasMovesEveryWayEvenWhenTheFlowFits() throws {
        let (view, _, _) = try makeFlowView(width: 2400, height: 1400)
        let document = view.documentView
        let start = clip(view).origin
        let from = document.convert(NSPoint(x: clip(view).minX + 20, y: clip(view).minY + 20), to: nil)
        // Empty space at the top left: a drag down and to the right shows what is above and to the left.
        XCTAssertNil(document.item(at: document.convert(from, from: nil)))
        document.beginPointer(atWindow: from)
        document.movePointer(toWindow: NSPoint(x: from.x + 150, y: from.y - 120))
        document.endPointer(atWindow: NSPoint(x: from.x + 150, y: from.y - 120))
        XCTAssertEqual(clip(view).origin.x, start.x - 150, accuracy: 0.5)
        XCTAssertEqual(clip(view).origin.y, start.y - 120, accuracy: 0.5)
        // Fit centers the flow, whatever was moved.
        view.fitAll()
        let content = document.contentFrame
        XCTAssertEqual(clip(view).midX, content.midX, accuracy: 1)
        XCTAssertEqual(clip(view).midY, content.midY, accuracy: 1)
    }

    func testDraggingACardMovesItWithItsEventsAndRemembersIt() throws {
        let (view, _, store) = try makeFlowView()
        let document = view.documentView
        let flow = view.flow
        let home = try XCTUnwrap(flow.screens.first { $0.name == "HomeScreen" })
        let sheet = try XCTUnwrap(home.events.first { $0.title == "sheet" })
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        let row = try XCTUnwrap(document.eventFrame(of: sheet.id))
        let scrolled = clip(view).origin
        let from = document.convert(NSPoint(x: card.midX, y: card.minY + 14), to: nil)
        document.beginPointer(atWindow: from)
        document.movePointer(toWindow: NSPoint(x: from.x + 90, y: from.y - 60))
        document.endPointer(atWindow: NSPoint(x: from.x + 90, y: from.y - 60))
        let moved = try XCTUnwrap(document.cardFrame(of: home.id))
        XCTAssertEqual(moved.minX, card.minX + 90, accuracy: 0.5)
        XCTAssertEqual(moved.minY, card.minY + 60, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(document.eventFrame(of: sheet.id)).minY, row.minY + 60, accuracy: 0.5, "Its events move with it")
        XCTAssertEqual(clip(view).origin, scrolled, "Moving a card does not move the view")
        XCTAssertNil(document.selectedID, "A drag is not a click")

        // The position is kept for the project and comes back with the map.
        let (again, _, _) = try makeFlowView(defaults: store)
        XCTAssertEqual(try XCTUnwrap(again.documentView.cardFrame(of: home.id)).minX, moved.minX, accuracy: 0.5)
        again.resetLayout()
        XCTAssertEqual(try XCTUnwrap(again.documentView.cardFrame(of: home.id)).minX, card.minX, accuracy: 0.5)
        let (fresh, _, _) = try makeFlowView(defaults: store)
        XCTAssertEqual(try XCTUnwrap(fresh.documentView.cardFrame(of: home.id)).minX, card.minX, accuracy: 0.5, "Reset forgets it")
    }

    func testFlowDetailsDescribeTheSelectedScreenOrEvent() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "UserFlowTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        try controller.loadProjectMap(try makeMap())
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        let flow = controller.userFlow.flow
        let home = try XCTUnwrap(flow.screens.first { $0.name == "HomeScreen" })
        let card = try XCTUnwrap(controller.userFlow.documentView.cardFrame(of: home.id))
        controller.userFlow.documentView.click(at: NSPoint(x: card.midX, y: card.minY + 12))
        let screenText = controller.inspectorText
        for expected in ["SCREEN DETAILS", "HomeScreen", "LEADS TO · 4", "NavigationLink → DetailScreen", "sheet → SettingsScreen",
                         "REACHED FROM · 1", "LoginScreen · Button \"Sign in\"", "TRIGGERS · 5", "Navigation", "Taps"] {
            XCTAssertTrue(screenText.contains(expected), "Missing \(expected) in:\n\(screenText)")
        }
        XCTAssertFalse(screenText.contains("NODE DETAILS"))

        let login = try XCTUnwrap(flow.screens.first { $0.name == "LoginScreen" })
        let signIn = try XCTUnwrap(login.events.first)
        let row = try XCTUnwrap(controller.userFlow.documentView.eventFrame(of: signIn.id))
        controller.userFlow.documentView.click(at: NSPoint(x: row.midX, y: row.midY))
        let eventText = controller.inspectorText
        for expected in ["EVENT DETAILS", "Button \"Sign in\"", "On LoginScreen", "Runs when the user taps it.",
                         "LEADS TO · 1", "LoginModel.submit → Coordinator.showHome → HomeScreen"] {
            XCTAssertTrue(eventText.contains(expected), "Missing \(expected) in:\n\(eventText)")
        }
        let open = try XCTUnwrap(controller.inspectorButton(titled: "Open in Tree"))
        open.performClick(nil)
        XCTAssertEqual(controller.viewMode, .tree)
        XCTAssertEqual(controller.flowTree.model.rootID, signIn.id)

        // Back in Flow, choosing a screen from the details moves to it.
        controller.setViewMode(.flow)
        controller.userFlow.documentView.click(at: NSPoint(x: row.midX, y: row.midY))
        let show = try XCTUnwrap(controller.inspectorButton(titled: "HomeScreen"))
        show.performClick(nil)
        XCTAssertEqual(controller.canvas.selectedNodeID, home.id)
        XCTAssertTrue(controller.inspectorText.contains("SCREEN DETAILS"))
    }
}
