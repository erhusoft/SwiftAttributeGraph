import AppKit
import XCTest
@testable import GraphViewStudio

/// The Quick Add menu of the Flow view: a small searchable popup at the point of work that adds what the library
/// offers, chosen by what is selected.
@MainActor
final class FlowQuickAddTests: XCTestCase {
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

    private func makeStudio(_ defaults: UserDefaults) throws -> (GraphStudioViewController, NSWindow) {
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
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "FlowQuickAddTests-\(UUID().uuidString)")! }

    private func item(_ id: String) throws -> FlowLibraryItem { try XCTUnwrap(FlowLibrary.item(id: id)) }

    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    private func pressA(_ document: UserFlowDocumentView, in window: NSWindow) throws {
        document.keyDown(with: try key("a", code: 0, in: window))
    }

    private func titles(_ items: [FlowLibraryItem]) -> [String] { items.map(\.title) }

    private let screenTitles = ["Blank", "List", "Detail", "Form", "Login", "Sign up", "Profile", "Settings", "Paywall", "Checkout",
                                "Welcome", "Permissions"]
    private let triggerTitles = ["Button", "Tap gesture", "Long press", "Appear", "Disappear", "Task", "Submit", "Change", "Drag", "Scroll", "Open URL",
                                 "Refresh", "Timer"]
    private let stepTitles = ["Open Page", "Open Sheet", "Popover", "Dismiss Page", "Dismiss Sheet", "Go To URL", "Show Alert", "Call Function", "Set Variable",
                              "Condition", "Delay", "Loop", "Animate"]

    // MARK: Model

    func testAStepInsertedAfterAnotherGoesRightAfterItInItsList() throws {
        var design = FlowDesign()
        let event = design.addEvent(to: "screen", title: "Button \"Go\"", kind: "Button")
        let first = design.add(.action(.dismissPage), into: .init(event: event))
        let condition = design.add(.condition(expression: "ok"), into: .init(event: event))
        let inside = design.add(.action(.showAlert(title: "Hi")), into: .init(event: event, parent: condition))
        let last = design.add(.action(.dismissSheet), into: .init(event: event))
        let added = try XCTUnwrap(design.insert(.action(.goToURL(url: "")), after: first))
        XCTAssertEqual(design.actions(of: event).map(\.id), [first, added, condition, last])
        let nested = try XCTUnwrap(design.insert(.delay(seconds: 0.5), after: inside))
        XCTAssertEqual(design.children(of: .init(event: event, parent: condition)).map(\.id), [inside, nested])
        XCTAssertNil(design.insert(.action(.dismissPage), after: "design:node:missing"))
    }

    // MARK: Context

    func testTheSelectionDecidesWhatIsOfferedAndTheSearchFilters() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)

        // Nothing selected: screen templates only.
        XCTAssertEqual(titles(flowView.quickAddItems(for: nil, query: "")), screenTitles)
        // A screen: triggers, actions and logic.
        XCTAssertEqual(titles(flowView.quickAddItems(for: home.id, query: "")), triggerTitles + stepTitles)
        // An event: actions and logic.
        XCTAssertEqual(titles(flowView.quickAddItems(for: appear.id, query: "")), stepTitles)
        // Any step, a condition, its Else row, a delay or an action: actions and logic.
        let condition = try XCTUnwrap(flowView.addLogic(.condition, into: .init(event: appear.id)))
        let delay = try XCTUnwrap(flowView.addLogic(.delay, into: .init(event: appear.id)))
        let page = try XCTUnwrap(flowView.addAction(.openPage, to: appear.id))
        for id in [condition, FlowDesign.elseID(of: condition), delay, page] {
            XCTAssertEqual(titles(flowView.quickAddItems(for: id, query: "")), stepTitles, id)
        }
        XCTAssertEqual(titles(flowView.quickAddItems(for: "nothing", query: "")), [])

        // The search is the library's: titles, keywords and kinds.
        XCTAssertEqual(titles(flowView.quickAddItems(for: appear.id, query: "sh")), ["Open Page", "Open Sheet", "Dismiss Sheet", "Show Alert"])
        XCTAssertEqual(titles(flowView.quickAddItems(for: nil, query: "sign")), ["Login", "Sign up"])
        XCTAssertEqual(titles(flowView.quickAddItems(for: home.id, query: "onTap")), ["Tap gesture"])
        XCTAssertEqual(titles(flowView.quickAddItems(for: appear.id, query: "  if ")), ["Condition"])
        XCTAssertEqual(titles(flowView.quickAddItems(for: nil, query: "sheet")), [], "Nothing selected offers no actions")
        XCTAssertEqual(flowView.quickAddSections(for: home.id, query: "").map(\.group.title),
                       ["Tap", "Lifecycle", "Input", "System", "Navigation", "Other", "Logic"])
    }

    // MARK: Opening

    func testPressingAOpensTheMenuAndEscapeClosesIt() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let menu = flowView.quickAddMenu
        XCTAssertFalse(flowView.isQuickAddShown)

        // Nothing selected: screen templates.
        document.selectedID = nil
        try pressA(document, in: window)
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(titles(menu.items), screenTitles)
        XCTAssertEqual(menu.query, "")
        XCTAssertTrue(menu.isSearchFocused, "Typing goes to its search")
        XCTAssertEqual(menu.highlightedItem?.title, "Blank")
        XCTAssertTrue(flowView.bounds.contains(menu.frame), "It shows inside the flow")
        XCTAssertTrue(menu.handle(#selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(flowView.isQuickAddShown)
        XCTAssertTrue(window.firstResponder === document, "The keyboard goes back to the flow")

        // With a modifier, or another key, it stays closed.
        document.keyDown(with: try key("a", code: 0, modifiers: .command, in: window))
        document.keyDown(with: try key("a", code: 0, modifiers: .shift, in: window))
        document.keyDown(with: try key("b", code: 11, in: window))
        XCTAssertFalse(flowView.isQuickAddShown)

        // A screen selected: what goes on it, anchored at its "+" button.
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        controller.showFlowDetails(home.id)
        try pressA(document, in: window)
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(titles(menu.items), triggerTitles + stepTitles)
        XCTAssertTrue(menu.placeholder.contains("HomeScreen"), menu.placeholder)
        let button = try XCTUnwrap(document.quickAddButtonFrame)
        let anchor = flowView.convert(button, from: document)
        let gapX = max(0, anchor.minX - menu.frame.maxX, menu.frame.minX - anchor.maxX)
        let gapY = max(0, anchor.minY - menu.frame.maxY, menu.frame.minY - anchor.maxY)
        XCTAssertLessThan(max(gapX, gapY), 24, "Next to the button: \(menu.frame) by \(anchor)")
        XCTAssertTrue(flowView.bounds.contains(menu.frame))

        // A press on the canvas closes it.
        document.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [],
                                                                  timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                  eventNumber: 0, clickCount: 1, pressure: 1)))
        XCTAssertFalse(flowView.isQuickAddShown)
    }

    func testAIsIgnoredWhileATextFieldIsEditing() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        controller.flowLibrary.focusSearch()
        try XCTSkipUnless(window.firstResponder is NSTextView, "The window gave the search no field editor")
        try pressA(flowView.documentView, in: window)
        XCTAssertFalse(flowView.isQuickAddShown)
    }

    // MARK: The "+" button

    func testThePlusButtonSitsOnTheSelectionAndOpensTheMenu() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        document.selectedID = nil
        XCTAssertNil(document.quickAddButtonFrame, "No selection, no button")

        // A card: on its top-right corner.
        controller.showFlowDetails(home.id)
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        let onCard = try XCTUnwrap(document.quickAddButtonFrame)
        XCTAssertEqual(onCard.midX, card.maxX, accuracy: 1)
        XCTAssertEqual(onCard.midY, card.minY, accuracy: 1)
        XCTAssertEqual(onCard.width, onCard.height)

        // An event row: inside it, at its right end.
        controller.showFlowDetails(appear.id)
        let row = try XCTUnwrap(document.eventFrame(of: appear.id))
        let onEvent = try XCTUnwrap(document.quickAddButtonFrame)
        XCTAssertTrue(row.contains(NSPoint(x: onEvent.midX, y: onEvent.midY)), "\(onEvent) in \(row)")
        XCTAssertLessThanOrEqual(onEvent.maxX, row.maxX)
        XCTAssertGreaterThan(onEvent.minX, row.midX)

        // A step row: the same.
        let delay = try XCTUnwrap(flowView.addLogic(.delay, into: .init(event: appear.id)))
        let stepRow = try XCTUnwrap(document.stepFrame(of: delay))
        let onStep = try XCTUnwrap(document.quickAddButtonFrame)
        XCTAssertTrue(stepRow.contains(NSPoint(x: onStep.midX, y: onStep.midY)), "\(onStep) in \(stepRow)")
        XCTAssertLessThanOrEqual(onStep.maxX, stepRow.maxX)

        // A click on it opens the menu for the selection, which stays.
        XCTAssertFalse(flowView.isQuickAddShown)
        document.click(at: NSPoint(x: onStep.midX, y: onStep.midY))
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(document.selectedID, delay)
        XCTAssertEqual(titles(flowView.quickAddMenu.items), stepTitles)
        flowView.closeQuickAdd()

        // On the card's corner, outside the card itself, too.
        controller.showFlowDetails(home.id)
        document.click(at: NSPoint(x: onCard.maxX - 2, y: onCard.minY + 2))
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(document.selectedID, home.id)
    }

    // MARK: Adding

    func testTypingArrowsAndReturnAddTheHighlightedItem() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let menu = flowView.quickAddMenu
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        controller.showFlowDetails(appear.id)
        try pressA(document, in: window)
        menu.setQuery("sh")
        XCTAssertEqual(titles(menu.items), ["Open Page", "Open Sheet", "Dismiss Sheet", "Show Alert"])
        XCTAssertEqual(menu.visibleHeadings, ["Navigation", "Other"])
        XCTAssertEqual(menu.highlightedItem?.title, "Open Page", "A search highlights its first match")
        XCTAssertTrue(menu.handle(#selector(NSResponder.moveDown(_:))))
        XCTAssertTrue(menu.handle(#selector(NSResponder.moveDown(_:))))
        XCTAssertEqual(menu.highlightedItem?.title, "Dismiss Sheet")
        XCTAssertTrue(menu.handle(#selector(NSResponder.moveUp(_:))))
        XCTAssertEqual(menu.highlightedItem?.title, "Open Sheet")
        menu.moveHighlight(by: -5)
        XCTAssertEqual(menu.highlightedItem?.title, "Open Page", "It stops at the first")
        menu.moveHighlight(by: 10)
        XCTAssertEqual(menu.highlightedItem?.title, "Show Alert", "It stops at the last")
        XCTAssertFalse(menu.handle(#selector(NSResponder.moveLeft(_:))), "Left and right edit the search")

        XCTAssertTrue(menu.handle(#selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(flowView.isQuickAddShown)
        let alert = try XCTUnwrap(flowView.flow.event(appear.id)?.steps.last)
        XCTAssertEqual(alert.action?.kind, .showAlert)
        XCTAssertEqual(document.selectedID, alert.id, "What was added is selected")
        XCTAssertEqual(controller.inspectedFlowStep, alert.id)
        XCTAssertTrue(window.firstResponder === document)

        // A search with no match adds nothing.
        try pressA(document, in: window)
        menu.setQuery("zzz")
        XCTAssertNil(menu.highlightedItem)
        XCTAssertTrue(menu.isShowingNoMatches)
        let before = flowView.design
        menu.handle(#selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(flowView.design, before)
        XCTAssertTrue(flowView.isQuickAddShown)
        flowView.closeQuickAdd()
    }

    func testClickingAnItemAddsIt() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let menu = flowView.quickAddMenu
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        controller.showFlowDetails(login.id)
        try pressA(document, in: window)
        let row = try XCTUnwrap(menu.itemFrame(of: "trigger.onAppear"))
        menu.click(at: NSPoint(x: row.midX, y: row.midY))
        XCTAssertFalse(flowView.isQuickAddShown)
        let added = try XCTUnwrap(flowView.flow.screen(login.id)?.events.last)
        XCTAssertTrue(added.isPlanned)
        XCTAssertEqual(added.kind, "onAppear")
        XCTAssertEqual(document.selectedID, added.id)
    }

    func testAddingChainsQuicklyWithA() throws {
        let defaults = freshDefaults()
        let (controller, window) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        let menu = flowView.quickAddMenu
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)

        func add(_ query: String) throws -> String {
            try pressA(document, in: window)
            XCTAssertTrue(flowView.isQuickAddShown)
            menu.setQuery(query)
            menu.handle(#selector(NSResponder.insertNewline(_:)))
            return try XCTUnwrap(document.selectedID)
        }

        // A → Condition → A → Open Page: the page goes inside the condition.
        controller.showFlowDetails(appear.id)
        let condition = try add("condition")
        XCTAssertEqual(flowView.design.node(condition)?.content, .condition(expression: "condition"))
        XCTAssertEqual(flowView.design.container(of: condition), .init(event: appear.id))
        let page = try add("open page")
        XCTAssertEqual(flowView.design.container(of: page), .init(event: appear.id, parent: condition))
        // An action selected: the next one goes right after it, in its branch.
        let alert = try add("show alert")
        XCTAssertEqual(flowView.design.children(of: .init(event: appear.id, parent: condition)).map(\.id), [page, alert])
        flowView.select(page)
        let url = try add("go to url")
        XCTAssertEqual(flowView.design.children(of: .init(event: appear.id, parent: condition)).map(\.id), [page, url, alert])

        // The Else row: into the else branch.
        flowView.select(FlowDesign.elseID(of: condition))
        let dismiss = try add("dismiss page")
        XCTAssertEqual(flowView.design.container(of: dismiss), .init(event: appear.id, parent: condition, branch: .otherwise))

        // A delay: inside it.
        flowView.select(appear.id)
        let delay = try add("delay")
        let sheet = try add("open sheet")
        XCTAssertEqual(flowView.design.container(of: sheet), .init(event: appear.id, parent: delay))

        // A screen: an action goes on a new button holding it; a trigger goes on the screen.
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        flowView.select(login.id)
        let popover = try add("popover")
        let button = try XCTUnwrap(flowView.flow.screen(login.id)?.events.last)
        XCTAssertTrue(button.isPlanned)
        XCTAssertEqual(button.title, "Button \"New\"")
        XCTAssertEqual(button.steps.map(\.id), [popover])
        flowView.select(login.id)
        let task = try add("task")
        XCTAssertEqual(flowView.flow.event(task)?.kind, "task")

        // Kept for the project.
        let (reopened, _) = try makeStudio(defaults)
        let design = reopened.userFlow.design
        XCTAssertEqual(design.children(of: .init(event: appear.id, parent: condition)).map(\.id), [page, url, alert])
        XCTAssertEqual(design.container(of: dismiss), .init(event: appear.id, parent: condition, branch: .otherwise))
        XCTAssertEqual(design.container(of: sheet), .init(event: appear.id, parent: delay))
        XCTAssertEqual(reopened.userFlow.flow.screen(login.id)?.events.filter(\.isPlanned).map(\.kind), ["Button", "task"])
    }

    func testATemplateGoesWhereTheMenuWasOpened() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let document = flowView.documentView
        document.selectedID = nil
        let visible = document.visibleRect
        let point = NSPoint(x: visible.maxX - 300, y: visible.minY + 60)
        flowView.showQuickAdd(at: point)
        XCTAssertTrue(flowView.isQuickAddShown)
        XCTAssertEqual(titles(flowView.quickAddMenu.items), screenTitles)
        flowView.quickAddMenu.setQuery("paywall")
        flowView.quickAddMenu.chooseHighlighted()
        let screen = try XCTUnwrap(flowView.flow.screens.first { $0.isPlanned })
        XCTAssertEqual(screen.name, "PaywallScreen")
        XCTAssertEqual(screen.events.count, 3)
        let card = try XCTUnwrap(document.cardFrame(of: screen.id))
        XCTAssertEqual(card.origin.x, point.x, accuracy: 0.5)
        XCTAssertEqual(card.origin.y, point.y, accuracy: 0.5)
        XCTAssertEqual(document.selectedID, screen.id)
        XCTAssertTrue(controller.inspectorText.contains("PLANNED SCREEN"), controller.inspectorText)

        // Then A goes on the new screen.
        XCTAssertEqual(titles(flowView.quickAddItems(for: document.selectedID, query: "")), triggerTitles + stepTitles)

        // With no point, a template goes where it shows and covers no card.
        document.selectedID = nil
        flowView.showQuickAdd()
        XCTAssertTrue(flowView.isQuickAddShown)
        let blank = try XCTUnwrap(flowView.quickAdd(try item("screen.blank")))
        let blankCard = try XCTUnwrap(document.cardFrame(of: blank))
        XCTAssertFalse(blankCard.intersects(card))
        XCTAssertTrue(document.visibleRect.intersects(blankCard))

        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.documentView.cardFrame(of: screen.id), card)
        XCTAssertEqual(reopened.userFlow.flow.screens.filter(\.isPlanned).map(\.name), ["PaywallScreen", "NewScreen"])
    }

    func testQuickAddOffersOnlyWhatFitsTheSelection() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        flowView.select(appear.id)
        let before = flowView.design
        XCTAssertNil(flowView.quickAdd(try item("screen.login")), "A template is not offered for an event")
        XCTAssertNil(flowView.quickAdd(try item("trigger.Button")), "Nor a trigger")
        XCTAssertEqual(flowView.design, before)
        flowView.select(nil)
        XCTAssertNil(flowView.quickAdd(try item("action.openPage")), "Nothing selected: no action")
        XCTAssertEqual(flowView.design, before)
    }

    // MARK: Library

    func testDoubleClickingAChipAddsItOnce() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        controller.showFlowDetails(home.id)
        let chip = try XCTUnwrap(controller.flowLibrary.chip(for: "trigger.onTapGesture"))
        let center = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, clicks: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                             pressure: 1))
        }
        func planned() -> Int { flowView.flow.screen(home.id)?.events.filter(\.isPlanned).count ?? 0 }

        // A single click adds as it always did.
        chip.mouseDown(with: try mouse(.leftMouseDown, clicks: 1))
        chip.mouseUp(with: try mouse(.leftMouseUp, clicks: 1))
        XCTAssertEqual(planned(), 1)

        // A double click adds one more, not two.
        controller.showFlowDetails(home.id)
        chip.mouseDown(with: try mouse(.leftMouseDown, clicks: 1))
        chip.mouseUp(with: try mouse(.leftMouseUp, clicks: 1))
        chip.mouseDown(with: try mouse(.leftMouseDown, clicks: 2))
        chip.mouseUp(with: try mouse(.leftMouseUp, clicks: 2))
        XCTAssertEqual(planned(), 2)
        XCTAssertEqual(flowView.flow.screen(home.id)?.events.last?.kind, "onTapGesture")
    }
}
