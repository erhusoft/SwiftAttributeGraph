import AppKit
import XCTest
@testable import GraphViewStudio

/// The library of the Flow view: screen templates, triggers and actions in the left sidebar, which a click adds to the
/// design as planned items.
@MainActor
final class FlowLibraryTests: XCTestCase {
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

    private func makeStudio(_ defaults: UserDefaults, mode: StudioViewMode = .flow) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = defaults
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": source], project: "App")
        try controller.loadProjectMap(map)
        controller.setViewMode(mode)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "FlowLibraryTests-\(UUID().uuidString)")! }

    private func item(_ id: String) throws -> FlowLibraryItem { try XCTUnwrap(FlowLibrary.item(id: id)) }

    // MARK: Catalog

    func testTabsAndSearchFilterTheCatalog() {
        func titles(_ tab: FlowLibraryTab, _ query: String = "", collapsed: Set<String> = []) -> [String] {
            FlowLibrary.sections(tab: tab, query: query, collapsed: collapsed).map(\.group.title)
        }
        func items(_ tab: FlowLibraryTab, _ query: String) -> [String] {
            FlowLibrary.sections(tab: tab, query: query, collapsed: []).flatMap(\.items).map(\.title)
        }
        XCTAssertEqual(titles(.all), ["Basics", "Account", "Commerce", "Onboarding", "Tap", "Lifecycle", "Input", "System", "Navigation", "Other", "Logic"])
        XCTAssertEqual(titles(.screens), ["Basics", "Account", "Commerce", "Onboarding"])
        XCTAssertEqual(titles(.triggers), ["Tap", "Lifecycle", "Input", "System"])
        XCTAssertEqual(titles(.actions), ["Navigation", "Other", "Logic"])
        XCTAssertEqual(FlowLibrary.sections(tab: .actions, query: "", collapsed: []).first?.items.map(\.title),
                       ["Open Page", "Open Sheet", "Popover", "Dismiss Page", "Dismiss Sheet"])

        // A search looks at titles, keywords and kinds, in every group; groups with no match go.
        XCTAssertEqual(items(.all, "sheet"), ["Open Sheet", "Dismiss Sheet"])
        XCTAssertEqual(items(.all, "sign in"), ["Login"])
        XCTAssertEqual(items(.all, "onTap"), ["Tap gesture"])
        XCTAssertEqual(items(.all, "list"), ["List", "Refresh"])
        XCTAssertEqual(titles(.all, "list"), ["Basics", "System"])
        XCTAssertEqual(items(.screens, "list"), ["List"], "The tab still limits a search")
        XCTAssertEqual(items(.all, "zzz"), [])

        // A closed group keeps its header without items; a search opens it.
        let closed = FlowLibrary.sections(tab: .screens, query: "", collapsed: ["screens.account"])
        XCTAssertEqual(closed.map(\.group.title), ["Basics", "Account", "Commerce", "Onboarding"])
        XCTAssertEqual(closed[1].isCollapsed, true)
        XCTAssertEqual(closed[1].items, [])
        XCTAssertEqual(closed[1].count, 4)
        XCTAssertEqual(FlowLibrary.sections(tab: .screens, query: "login", collapsed: ["screens.account"]).first?.items.map(\.title), ["Login"])
    }

    func testEveryKindTheLibraryAddsCanBeChosenInTheDetails() {
        let ids = FlowLibrary.items.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "Item ids are unique")
        for item in FlowLibrary.items {
            let kinds = item.eventKind.map { [$0] } ?? item.screenTemplate?.events.map(\.kind) ?? []
            for kind in kinds { XCTAssertTrue(FlowDesign.eventKinds.contains(kind), "\(item.id): \(kind)") }
        }
        for kind in ["onDisappear", "onOpenURL", "refreshable"] { XCTAssertTrue(FlowDesign.eventKinds.contains(kind), kind) }
        XCTAssertEqual(FlowDesign.defaultTitle(for: "Button"), "Button \"New\"")
        XCTAssertEqual(FlowDesign.defaultTitle(for: "sheet"), "sheet")
    }

    func testATemplateAddsAScreenWithItsEvents() throws {
        var design = FlowDesign()
        let template = try XCTUnwrap(try item("screen.login").screenTemplate)
        let first = design.addScreen(template)
        let second = design.addScreen(template)
        XCTAssertEqual(design.screens.map(\.name), ["LoginScreen", "LoginScreen 2"])
        XCTAssertEqual(design.events.filter { $0.screen == first }.map(\.title), ["Button \"Sign in\"", "Button \"Forgot password?\""])
        XCTAssertEqual(design.events.filter { $0.screen == second }.map(\.kind), ["Button", "Button"])
        let list = try XCTUnwrap(try item("screen.list").screenTemplate)
        XCTAssertEqual(list.events.map(\.title), ["onTapGesture", "refreshable", "task"], "Modifiers keep their bare name")
        let third = design.addScreen(template, avoiding: ["LoginScreen 3"])
        XCTAssertEqual(design.screens.first { $0.id == third }?.name, "LoginScreen 4", "Names of real screens are avoided too")
    }

    // MARK: Sidebar

    func testTheSidebarIsTheLibraryInFlowModeOnly() throws {
        let (controller, _) = try makeStudio(freshDefaults(), mode: .global)
        XCTAssertFalse(controller.isFlowLibraryShown)
        XCTAssertTrue(controller.isNavigatorOutlineShown)
        controller.setViewMode(.flow)
        XCTAssertTrue(controller.isFlowLibraryShown)
        XCTAssertFalse(controller.isNavigatorOutlineShown)
        let library = controller.flowLibrary
        XCTAssertEqual(library.tab, .all)
        XCTAssertEqual(library.visibleGroupTitles, ["Basics", "Account", "Commerce", "Onboarding", "Tap", "Lifecycle", "Input", "System",
                                                    "Navigation", "Other", "Logic"])
        XCTAssertNotNil(library.chip(for: "screen.login"))
        XCTAssertEqual(library.searchPlaceholder, "Search button, sheet, list…")

        // The tabs and the search filter what it shows.
        library.setTab(.actions)
        XCTAssertEqual(library.visibleItemTitles, ["Open Page", "Open Sheet", "Popover", "Dismiss Page", "Dismiss Sheet", "Go To URL", "Show Alert", "Call Function", "Set Variable",
                                                   "Condition", "Delay", "Loop", "Animate"])
        try XCTUnwrap(library.tabButton(.screens)).performClick(nil)
        XCTAssertEqual(library.tab, .screens)
        XCTAssertEqual(library.visibleGroupTitles, ["Basics", "Account", "Commerce", "Onboarding"])
        XCTAssertNil(library.chip(for: "trigger.Button"))
        library.setTab(.all)
        library.setQuery("sheet")
        XCTAssertEqual(library.visibleItemTitles, ["Open Sheet", "Dismiss Sheet"])
        XCTAssertEqual(library.visibleGroupTitles, ["Navigation"])
        library.setQuery("")

        // A group's header closes and opens it.
        try XCTUnwrap(library.groupHeader("screens.basics")).performClick(nil)
        XCTAssertNil(library.chip(for: "screen.list"))
        XCTAssertTrue(library.visibleGroupTitles.contains("Basics"))
        try XCTUnwrap(library.groupHeader("screens.basics")).performClick(nil)
        XCTAssertNotNil(library.chip(for: "screen.list"))

        // Tree has its triggers outline again, and the other modes the nodes.
        controller.setViewMode(.tree)
        XCTAssertFalse(controller.isFlowLibraryShown)
        XCTAssertTrue(controller.isNavigatorOutlineShown)
        XCTAssertFalse(controller.navigatorTriggerSections.isEmpty)
        controller.setViewMode(.flow)
        XCTAssertTrue(controller.isFlowLibraryShown)
        controller.setViewMode(.memory)
        XCTAssertFalse(controller.isFlowLibraryShown)
        XCTAssertTrue(controller.isNavigatorOutlineShown)
        XCTAssertFalse(controller.navigatorModules.isEmpty)
    }

    func testClickingATemplateAddsAPlannedScreenInViewAndSelectsIt() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        let real = flowView.flow.screens.map(\.id)
        try XCTUnwrap(controller.flowLibrary.chip(for: "screen.paywall")).performClick(nil)

        let screen = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        XCTAssertEqual(screen.name, "PaywallScreen")
        XCTAssertEqual(screen.events.map(\.title), ["Button \"Subscribe\"", "Button \"Restore purchases\"", "Button \"Not now\""])
        XCTAssertTrue(screen.events.allSatisfy(\.isPlanned))
        XCTAssertEqual(document.selectedID, screen.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED SCREEN"), controller.inspectorText)
        XCTAssertTrue(controller.inspectorText.contains("PaywallScreen"), controller.inspectorText)
        let card = try XCTUnwrap(document.cardFrame(of: screen.id))
        XCTAssertTrue(document.visibleRect.intersects(card), "It shows where the user looks")
        for id in real {
            XCTAssertFalse(try XCTUnwrap(document.cardFrame(of: id)).intersects(card), "It covers no other card")
        }
        XCTAssertNotNil(document.positions[screen.id], "It is placed, not left to the columns")

        // A second one gets its own name and its own place.
        try XCTUnwrap(controller.flowLibrary.chip(for: "screen.paywall")).performClick(nil)
        let again = try XCTUnwrap(flowView.flow.screens.last { $0.isPlanned })
        XCTAssertEqual(again.name, "PaywallScreen 2")
        XCTAssertFalse(try XCTUnwrap(document.cardFrame(of: again.id)).intersects(card))

        // A real screen's name is not reused.
        try XCTUnwrap(controller.flowLibrary.chip(for: "screen.login")).performClick(nil)
        XCTAssertEqual(flowView.flow.screens.last { $0.isPlanned }?.name, "LoginScreen 2")
        flowView.remove(try XCTUnwrap(flowView.flow.screens.last { $0.isPlanned }).id)

        // Both are kept for the project, where they were put.
        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.flow.screens.filter(\.isPlanned).map(\.name), ["PaywallScreen", "PaywallScreen 2"])
        XCTAssertEqual(reopened.userFlow.flow.screen(screen.id)?.events.count, 3)
        XCTAssertEqual(reopened.userFlow.documentView.cardFrame(of: screen.id), card)
    }

    func testClickingATriggerAddsItToTheSelectedScreen() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let library = controller.flowLibrary
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })

        // Nothing selected: nothing is added, and the library says why.
        controller.showFlowDetails(home.id)
        flowView.documentView.click(at: NSPoint(x: 5, y: 5))
        XCTAssertNil(flowView.documentView.selectedID)
        XCTAssertTrue(library.targetHint.contains("Select a screen"), library.targetHint)
        let before = flowView.design
        try XCTUnwrap(library.chip(for: "trigger.onTapGesture")).performClick(nil)
        XCTAssertEqual(flowView.design, before)

        // A real screen selected: a planned event goes on it.
        controller.showFlowDetails(home.id)
        XCTAssertTrue(library.targetHint.contains("HomeScreen"), library.targetHint)
        try XCTUnwrap(library.chip(for: "trigger.onTapGesture")).performClick(nil)
        let tap = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertTrue(tap.isPlanned)
        XCTAssertEqual(tap.kind, "onTapGesture")
        XCTAssertEqual(tap.title, "onTapGesture")
        XCTAssertEqual(flowView.documentView.selectedID, tap.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED EVENT"), controller.inspectorText)

        // An event selected: its screen gets the next one.
        try XCTUnwrap(library.chip(for: "trigger.Button")).performClick(nil)
        let button = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertEqual(button.kind, "Button")
        XCTAssertEqual(button.title, "Button \"New\"")
        XCTAssertEqual(flowView.documentView.selectedID, button.id)

        // On a planned screen too.
        try XCTUnwrap(library.chip(for: "screen.blank")).performClick(nil)
        let blank = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        XCTAssertEqual(blank.name, "NewScreen")
        XCTAssertTrue(blank.events.isEmpty)
        try XCTUnwrap(library.chip(for: "trigger.onOpenURL")).performClick(nil)
        XCTAssertEqual(flowView.flow.screen(blank.id)?.events.map(\.title), ["onOpenURL"])

        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.flow.screen(home.id)?.events.filter(\.isPlanned).map(\.kind), ["onTapGesture", "Button"])
        XCTAssertEqual(reopened.userFlow.flow.screen(blank.id)?.events.map(\.kind), ["onOpenURL"])
    }

    // MARK: Dragging

    func testAChipIsDraggedWithItsItemOnThePasteboard() throws {
        let item = try item("action.openPage")
        let chip = FlowLibraryChip(item: item, color: .white)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("FlowLibraryTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([chip.pasteboardItem()]))
        XCTAssertEqual(FlowLibrary.item(from: pasteboard), item)
        pasteboard.clearContents()
        pasteboard.setString("Not an item", forType: .string)
        XCTAssertNil(FlowLibrary.item(from: pasteboard))
        pasteboard.releaseGlobally()
        XCTAssertTrue(UserFlowView(frame: .zero).documentView.registeredDraggedTypes.contains(FlowLibrary.pasteboardTypeName),
                      "The flow takes chips dropped on it")
    }

    func testHoveringWithAChipMarksWhereItWouldGo() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        let planned = try XCTUnwrap(flowView.addEvent(to: home.id, kind: "Button"))
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        let appearRow = try XCTUnwrap(document.eventFrame(of: appear.id))
        let plannedRow = try XCTUnwrap(document.eventFrame(of: planned))
        let empty = NSPoint(x: document.contentFrame.maxX + 300, y: document.contentFrame.minY + 40)
        let button = try item("trigger.Button"), template = try item("screen.form")

        XCTAssertTrue(document.updateLibraryHover(button, at: NSPoint(x: card.midX, y: card.minY + 20)))
        XCTAssertEqual(document.libraryHover, .screen(home.id), "On a card: the screen")
        XCTAssertTrue(document.updateLibraryHover(button, at: NSPoint(x: appearRow.midX, y: appearRow.midY)))
        XCTAssertEqual(document.libraryHover, .screen(home.id), "On a real event: its screen")
        XCTAssertTrue(document.updateLibraryHover(button, at: NSPoint(x: plannedRow.midX, y: plannedRow.midY)))
        XCTAssertEqual(document.libraryHover, .event(planned), "On a planned event: the event, whose kind it changes")
        XCTAssertFalse(document.updateLibraryHover(button, at: empty), "A trigger on empty canvas goes nowhere")
        XCTAssertNil(document.libraryHover)
        XCTAssertTrue(document.updateLibraryHover(template, at: empty))
        XCTAssertEqual(document.libraryHover, .canvas(empty), "A template goes where it is dropped")
        document.clearLibraryHover()
        XCTAssertNil(document.libraryHover)
    }

    func testDroppingATemplatePutsItsCardAtTheDropPoint() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        let point = NSPoint(x: document.contentFrame.maxX + 300, y: document.contentFrame.minY + 40)
        XCTAssertTrue(flowView.drop(try item("screen.checkout"), at: point))
        let screen = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        XCTAssertEqual(screen.name, "CheckoutScreen")
        XCTAssertEqual(screen.events.map(\.title), ["Button \"Pay\"", "Button \"Cancel\""])
        let card = try XCTUnwrap(document.cardFrame(of: screen.id))
        XCTAssertEqual(card.origin.x, point.x, accuracy: 0.5)
        XCTAssertEqual(card.origin.y, point.y, accuracy: 0.5)
        XCTAssertEqual(document.selectedID, screen.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED SCREEN"), controller.inspectorText)
        XCTAssertNil(document.libraryHover, "The mark goes once it is dropped")

        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.documentView.cardFrame(of: screen.id), card)
    }

    func testDroppingATriggerOnACardOrAPlannedEvent() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        let signIn = try XCTUnwrap(login.events.first)

        // On a card: a planned event on that screen, selected.
        let homeCard = try XCTUnwrap(document.cardFrame(of: home.id))
        XCTAssertTrue(flowView.drop(try item("trigger.Button"), at: NSPoint(x: homeCard.midX, y: homeCard.minY + 20)))
        let added = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertTrue(added.isPlanned)
        XCTAssertEqual(added.title, "Button \"New\"")
        XCTAssertEqual(document.selectedID, added.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED EVENT"), controller.inspectorText)

        // On a real event: the event stays, its screen gets a new one.
        let signInRow = try XCTUnwrap(document.eventFrame(of: signIn.id))
        XCTAssertTrue(flowView.drop(try item("trigger.onAppear"), at: NSPoint(x: signInRow.midX, y: signInRow.midY)))
        XCTAssertEqual(flowView.flow.event(signIn.id)?.kind, "Button")
        XCTAssertEqual(flowView.flow.screen(login.id)?.events.last?.kind, "onAppear")

        // On a planned event: its kind changes, and a title that only named the kind follows it.
        let row = try XCTUnwrap(document.eventFrame(of: added.id))
        XCTAssertTrue(flowView.drop(try item("trigger.onTapGesture"), at: NSPoint(x: row.midX, y: row.midY)))
        XCTAssertEqual(flowView.flow.event(added.id)?.kind, "onTapGesture")
        XCTAssertEqual(flowView.flow.event(added.id)?.title, "onTapGesture")
        XCTAssertEqual(document.selectedID, added.id)
        flowView.rename(added.id, to: "Show details")
        XCTAssertTrue(flowView.drop(try item("trigger.onLongPressGesture"), at: NSPoint(x: row.midX, y: row.midY)))
        XCTAssertEqual(flowView.flow.event(added.id)?.kind, "onLongPressGesture")
        XCTAssertEqual(flowView.flow.event(added.id)?.title, "Show details", "A title the user wrote stays")
        XCTAssertEqual(flowView.flow.screen(home.id)?.events.filter(\.isPlanned).count, 1, "No event was added")

        // On empty canvas: nothing.
        let design = flowView.design
        XCTAssertFalse(flowView.drop(try item("trigger.task"), at: NSPoint(x: document.contentFrame.maxX + 300, y: document.contentFrame.minY)))
        XCTAssertEqual(flowView.design, design)

        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.flow.event(added.id)?.kind, "onLongPressGesture")
        XCTAssertEqual(reopened.userFlow.flow.screen(login.id)?.events.last?.kind, "onAppear")
    }
}
