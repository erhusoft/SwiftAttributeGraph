import AppKit
import XCTest
@testable import GraphViewStudio

/// Planned triggers with ordered actions: a trigger (a Button, an onAppear…) runs actions that open a page, a sheet or
/// a popover, dismiss one, go to a URL or show an alert. Real events can hold planned actions too.
@MainActor
final class FlowActionTests: XCTestCase {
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

    private func makeMap() throws -> ProjectMap {
        try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/Screens.swift": source], project: "App")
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

    private func freshDefaults() -> UserDefaults { UserDefaults(suiteName: "FlowActionTests-\(UUID().uuidString)")! }

    // MARK: Model

    func testActionsDescribeThemselvesAndRoundTrip() throws {
        let names = ["s1": "LoginScreen"]
        let name: (String) -> String? = { names[$0] }
        let sheet = FlowAction.openSheet(target: "s1", detent: .medium, grabber: true, swipeToDismiss: false)
        XCTAssertEqual(sheet.title(screenName: name), "Open Sheet → LoginScreen · medium")
        XCTAssertEqual(FlowAction.openPage(target: nil, style: .fullScreen).title(screenName: name), "Open Page → no screen · full screen")
        XCTAssertEqual(FlowAction.popover(target: "s1").title(screenName: name), "Popover → LoginScreen")
        XCTAssertEqual(FlowAction.dismissSheet.title(screenName: name), "Dismiss Sheet")
        XCTAssertEqual(FlowAction.goToURL(url: "https://example.com").title(screenName: name), "Go To URL · https://example.com")
        XCTAssertEqual(FlowAction.showAlert(title: "Oops").title(screenName: name), "Show Alert · \"Oops\"")
        XCTAssertEqual(sheet.styleLabel, "sheet · medium")
        XCTAssertEqual(FlowAction.openPage(target: "s1", style: .push).styleLabel, "push")
        XCTAssertNil(FlowAction.goToURL(url: "x").styleLabel)
        XCTAssertEqual(sheet.target, "s1")
        XCTAssertEqual(sheet.withTarget("s2").target, "s2")
        XCTAssertEqual(FlowAction.dismissPage.withTarget("s2"), .dismissPage, "Only navigation that opens a screen has a target")
        XCTAssertEqual(FlowAction.Kind.allCases.filter(\.takesTarget), [.openPage, .openSheet, .popover])
        XCTAssertEqual(FlowAction.Kind.allCases.map(\.title),
                       ["Open Page", "Open Sheet", "Popover", "Dismiss Page", "Dismiss Sheet", "Go To URL", "Show Alert", "Call Function", "Set Variable"])
        for kind in FlowAction.Kind.allCases {
            XCTAssertEqual(kind.defaultAction.kind, kind)
            XCTAssertNil(kind.defaultAction.target, "\(kind) starts with no target")
            let data = try JSONEncoder().encode(kind.defaultAction)
            XCTAssertEqual(try JSONDecoder().decode(FlowAction.self, from: data), kind.defaultAction)
        }
        XCTAssertEqual(try JSONDecoder().decode(FlowAction.self, from: JSONEncoder().encode(sheet)), sheet)
    }

    func testEditingTheActionsOfAnEvent() throws {
        var design = FlowDesign()
        let home = design.addScreen(named: "Home")
        let detail = design.addScreen(named: "Detail")
        let event = design.addEvent(to: home, title: "Button \"Open\"", kind: "Button")
        let open = design.addAction(.openPage(target: detail, style: .push), to: event)
        let alert = design.addAction(.showAlert(title: "Hi"), to: event)
        let url = design.addAction(.goToURL(url: "https://a.b"), to: event)
        XCTAssertEqual(design.actions(of: event).map(\.id), [open, alert, url])
        design.move(url, by: -1)
        XCTAssertEqual(design.actions(of: event).map(\.id), [open, url, alert])
        design.move(open, by: -1)
        XCTAssertEqual(design.actions(of: event).map(\.id), [open, url, alert], "The first stays first")
        design.setAction(alert, .showAlert(title: "Hello"))
        XCTAssertEqual(design.action(alert), .showAlert(title: "Hello"))
        design.setTarget(of: url, to: home)
        XCTAssertEqual(design.action(url), .goToURL(url: "https://a.b"), "A URL has no target")

        // The port drag: an event gets an Open Page push, once per screen.
        XCTAssertNotNil(design.addLink(from: event, to: home))
        XCTAssertNil(design.addLink(from: event, to: home))
        XCTAssertEqual(design.actions(of: event).last.flatMap { design.action($0.id) }, .openPage(target: home, style: .push))

        // Removing a screen keeps the actions that led there, with no target.
        design.remove(detail)
        XCTAssertEqual(design.action(open), .openPage(target: nil, style: .push))
        // Removing an action, then the event with the rest.
        design.remove(alert)
        XCTAssertNil(design.action(alert))
        design.remove(event)
        XCTAssertTrue(design.nodes.isEmpty)
        XCTAssertFalse(FlowDesign.eventKinds.contains("sheet"), "Kinds are triggers; navigation is an action")
        XCTAssertTrue(FlowDesign.eventKinds.contains("Button") && FlowDesign.eventKinds.contains("refreshable"))

        var saved = FlowDesign()
        let a = saved.addScreen(named: "A")
        let tap = saved.addEvent(to: a, title: "Tap", kind: "onTapGesture")
        saved.addAction(.openSheet(target: a, detent: .both, grabber: false, swipeToDismiss: true), to: tap)
        saved.addAction(.dismissPage, to: "real-event")
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(saved)), saved)
    }

    func testOldDesignsDecodeIntoActions() throws {
        let json = """
        {"screens":[{"id":"design:screen:A","name":"Profile"},{"id":"design:screen:B","name":"Settings"}],
         "events":[
           {"id":"design:event:1","screen":"design:screen:A","title":"sheet","kind":"sheet"},
           {"id":"design:event:2","screen":"design:screen:A","title":"Open settings","kind":"fullScreenCover"},
           {"id":"design:event:3","screen":"design:screen:A","title":"Button \\"Go\\"","kind":"Button"},
           {"id":"design:event:4","screen":"design:screen:B","title":"NavigationLink","kind":"NavigationLink"},
           {"id":"design:event:5","screen":"design:screen:B","title":"popover","kind":"popover"}
         ],
         "links":[
           {"id":"design:link:a","event":"design:event:1","to":"design:screen:B"},
           {"id":"design:link:b","event":"design:event:2","to":"design:screen:B"},
           {"id":"design:link:c","event":"design:event:3","to":"design:screen:B"},
           {"id":"design:link:d","event":"real.event","to":"design:screen:A"},
           {"id":"design:link:e","event":"design:event:5","to":"design:screen:A"}
         ]}
        """
        let design = try JSONDecoder().decode(FlowDesign.self, from: Data(json.utf8))
        XCTAssertEqual(design.events.map(\.kind), ["Button", "Button", "Button", "Button", "Button"], "Every event is a trigger now")
        XCTAssertEqual(design.events.map(\.title), ["Button \"New\"", "Open settings", "Button \"Go\"", "Button \"New\"", "Button \"New\""],
                       "A title that only named the old kind becomes a button's; a written one stays")
        XCTAssertEqual(design.action("design:link:a"), .openSheet(target: "design:screen:B", detent: .medium, grabber: true, swipeToDismiss: true))
        XCTAssertEqual(design.action("design:link:b"), .openPage(target: "design:screen:B", style: .fullScreen))
        XCTAssertEqual(design.action("design:link:c"), .openPage(target: "design:screen:B", style: .push))
        XCTAssertEqual(design.action("design:link:d"), .openPage(target: "design:screen:A", style: .push), "A link on a real event")
        XCTAssertEqual(design.action("design:link:e"), .popover(target: "design:screen:A"))
        XCTAssertEqual(design.actions(of: "design:event:4").compactMap { design.action($0.id) }, [.openPage(target: nil, style: .push)],
                       "A navigation event with no link keeps its intent with no target")
        // Saved again, it is in the new format and reads the same.
        let again = try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design))
        XCTAssertEqual(again, design)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(design)) as? [String: Any])
        XCTAssertNil(object["links"])
        // An empty or partial object decodes too.
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: Data("{}".utf8)), FlowDesign())
    }

    // MARK: Flow

    func testActionsBecomeRowsAndTransitionsOfTheFlow() throws {
        let real = UserFlow.build(try makeMap())
        let login = try XCTUnwrap(real.screens.first { $0.name == "LoginScreen" })
        let home = try XCTUnwrap(real.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        var design = FlowDesign()
        let settings = design.addScreen(named: "Settings")
        let gear = design.addEvent(to: home.id, title: "Button \"Settings\"", kind: "Button")
        let sheet = design.addAction(.openSheet(target: settings, detent: .large, grabber: true, swipeToDismiss: true), to: gear)
        let alert = design.addAction(.showAlert(title: "Saved"), to: gear)
        let close = design.addEvent(to: settings, title: "Button \"Close\"", kind: "Button")
        let dismiss = design.addAction(.dismissSheet, to: close)
        let push = design.addAction(.openPage(target: login.id, style: .push), to: appear.id)
        let open = design.addAction(.openPage(target: nil, style: .push), to: gear)

        let flow = real.applying(design)
        XCTAssertEqual(flow.event(gear)?.steps.map(\.id), [sheet, alert, open])
        XCTAssertEqual(flow.event(appear.id)?.steps.map(\.id), [push], "A real event holds planned actions too")
        XCTAssertEqual(flow.step(alert)?.event, gear)
        let toSettings = try XCTUnwrap(flow.transitions.first { $0.link == sheet })
        XCTAssertEqual(toSettings.from, home.id)
        XCTAssertEqual(toSettings.event, gear)
        XCTAssertEqual(toSettings.to, settings)
        XCTAssertTrue(toSettings.isNavigation)
        XCTAssertEqual(toSettings.label, "sheet · large")
        XCTAssertFalse(flow.transitions.contains { $0.link == alert || $0.link == open }, "No arrow without a screen")
        XCTAssertEqual(flow.transitions.first { $0.link == push }?.to, login.id)

        // Dismiss: back to every screen that leads here.
        let back = flow.transitions.filter { $0.link == dismiss }
        XCTAssertEqual(back.map(\.to), [home.id])
        XCTAssertTrue(back.allSatisfy { $0.isBack && $0.isDismiss })
        XCTAssertEqual(flow.layers[settings], 2, "A dismiss does not change the columns")

        // The card makes room for the rows; each row is inside its card, under its event, with a port when it opens a screen.
        let layout = UserFlowLayout.layout(flow)
        let card = try XCTUnwrap(layout.cards[home.id])
        XCTAssertEqual(card.height, UserFlowLayout.cardHeight(eventCount: 2, stepCount: 4))
        XCTAssertGreaterThan(UserFlowLayout.cardHeight(eventCount: 2, stepCount: 4), UserFlowLayout.cardHeight(eventCount: 2))
        let gearRow = try XCTUnwrap(layout.events[gear])
        var previous = gearRow
        for id in [sheet, alert, open] {
            let row = try XCTUnwrap(layout.steps[id])
            XCTAssertTrue(card.contains(row))
            XCTAssertEqual(row.minY, previous.maxY, accuracy: 0.5)
            XCTAssertGreaterThan(row.minX, gearRow.minX, "Indented under its event")
            previous = row
        }
    }

    // MARK: Library

    func testTheActionsTabIsNavigationAndOther() {
        let sections = FlowLibrary.sections(tab: .actions, query: "", collapsed: [])
        XCTAssertEqual(sections.prefix(2).map(\.group.title), ["Navigation", "Other"])
        XCTAssertEqual(sections.first?.items.map(\.title), ["Open Page", "Open Sheet", "Popover", "Dismiss Page", "Dismiss Sheet"])
        XCTAssertEqual(sections[1].items.map(\.title), ["Go To URL", "Show Alert", "Call Function", "Set Variable"])
        XCTAssertEqual(FlowLibrary.item(id: "action.openSheet")?.actionKind, .openSheet)
        XCTAssertFalse(FlowLibrary.items.contains { $0.eventKind.map(SwiftDeclaration.navigationEvents.contains) == true })
    }

    func testClickingAnActionAddsItToTheSelectedEventOrANewButton() throws {
        let defaults = freshDefaults()
        let (controller, _) = try makeStudio(defaults)
        let flowView = controller.userFlow
        let library = controller.flowLibrary
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)

        // Nothing selected: nothing.
        flowView.documentView.click(at: NSPoint(x: 5, y: 5))
        let before = flowView.design
        try XCTUnwrap(library.chip(for: "action.openSheet")).performClick(nil)
        XCTAssertEqual(flowView.design, before)

        // A screen selected: a new button holds the action.
        controller.showFlowDetails(home.id)
        try XCTUnwrap(library.chip(for: "action.openSheet")).performClick(nil)
        let button = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertTrue(button.isPlanned)
        XCTAssertEqual(button.kind, "Button")
        XCTAssertEqual(button.title, "Button \"New\"")
        let sheet = try XCTUnwrap(button.steps.first)
        XCTAssertEqual(flowView.design.action(sheet.id), FlowAction.Kind.openSheet.defaultAction)
        XCTAssertEqual(flowView.documentView.selectedID, sheet.id, "The new action is selected")
        XCTAssertTrue(controller.inspectorText.contains("PLANNED EVENT"), controller.inspectorText)
        XCTAssertEqual(controller.inspectedFlowStep, sheet.id)
        XCTAssertTrue(library.targetHint.contains("Button \"New\""), library.targetHint)

        // The action selected: the next one goes on the same event.
        try XCTUnwrap(library.chip(for: "action.showAlert")).performClick(nil)
        XCTAssertEqual(flowView.flow.event(button.id)?.steps.count, 2)
        // A real event selected: it gets the action.
        controller.showFlowDetails(appear.id)
        try XCTUnwrap(library.chip(for: "action.goToURL")).performClick(nil)
        XCTAssertEqual(flowView.flow.event(appear.id)?.steps.compactMap { flowView.design.action($0.id)?.kind }, [.goToURL])

        let (reopened, _) = try makeStudio(defaults)
        XCTAssertEqual(reopened.userFlow.flow.event(button.id)?.steps.count, 2)
        XCTAssertEqual(reopened.userFlow.flow.event(appear.id)?.steps.count, 1)
    }

    func testDroppingAnActionOnAnEventOrACard() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        let signIn = try XCTUnwrap(login.events.first)
        let item = try XCTUnwrap(FlowLibrary.item(id: "action.openPage"))

        // On a real event row: the event gets it.
        let row = try XCTUnwrap(document.eventFrame(of: signIn.id))
        XCTAssertTrue(document.updateLibraryHover(item, at: NSPoint(x: row.midX, y: row.midY)))
        XCTAssertEqual(document.libraryHover, .event(signIn.id))
        XCTAssertTrue(flowView.drop(item, at: NSPoint(x: row.midX, y: row.midY)))
        let page = try XCTUnwrap(flowView.flow.event(signIn.id)?.steps.first)
        XCTAssertEqual(flowView.design.action(page.id), .openPage(target: nil, style: .push))

        // On its action row: the same event.
        let stepRow = try XCTUnwrap(document.stepFrame(of: page.id))
        XCTAssertTrue(flowView.drop(try XCTUnwrap(FlowLibrary.item(id: "action.dismissPage")), at: NSPoint(x: stepRow.midX, y: stepRow.midY)))
        XCTAssertEqual(flowView.flow.event(signIn.id)?.steps.count, 2)

        // On a card: a new button there.
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        XCTAssertTrue(flowView.drop(try XCTUnwrap(FlowLibrary.item(id: "action.popover")), at: NSPoint(x: card.midX, y: card.minY + 20)))
        let button = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertTrue(button.isPlanned)
        XCTAssertEqual(button.steps.compactMap { flowView.design.action($0.id) }, [.popover(target: nil)])

        // A trigger dropped on an action row goes to its event's screen or turns its planned event.
        let popoverRow = try XCTUnwrap(document.stepFrame(of: try XCTUnwrap(button.steps.first).id))
        XCTAssertTrue(flowView.drop(try XCTUnwrap(FlowLibrary.item(id: "trigger.onAppear")), at: NSPoint(x: popoverRow.midX, y: popoverRow.midY)))
        XCTAssertEqual(flowView.flow.event(button.id)?.kind, "onAppear")
    }

    // MARK: Canvas

    func testDraggingFromAnActionsPortSetsItsTarget() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        let event = try XCTUnwrap(flowView.addEvent(to: home.id, kind: "Button"))
        let sheet = try XCTUnwrap(flowView.addAction(.openSheet, to: event))
        let alert = try XCTUnwrap(flowView.addAction(.showAlert, to: event))
        let port = try XCTUnwrap(document.portFrame(of: sheet))
        let card = try XCTUnwrap(document.cardFrame(of: home.id))
        XCTAssertEqual(port.midX, card.maxX, accuracy: 0.5)
        XCTAssertEqual(port.midY, try XCTUnwrap(document.stepFrame(of: sheet)).midY, accuracy: 0.5)
        XCTAssertNil(document.portFrame(of: alert), "An alert opens no screen: no port")

        let target = try XCTUnwrap(document.cardFrame(of: login.id))
        let start = document.convert(NSPoint(x: port.midX, y: port.midY), to: nil)
        let drop = document.convert(NSPoint(x: target.midX, y: target.midY), to: nil)
        document.beginPointer(atWindow: start)
        document.movePointer(toWindow: drop)
        XCTAssertEqual(document.pendingLink?.source, sheet)
        XCTAssertEqual(document.pendingLink?.target, login.id)
        document.endPointer(atWindow: drop)
        XCTAssertEqual(flowView.design.action(sheet)?.target, login.id)
        XCTAssertEqual(flowView.flow.event(event)?.steps.count, 2, "No action was added")
        let transition = try XCTUnwrap(flowView.flow.transitions.first { $0.link == sheet })
        XCTAssertEqual(transition.to, login.id)

        // From the event's own port: an Open Page push is appended.
        let eventPort = try XCTUnwrap(document.portFrame(of: event))
        let from = document.convert(NSPoint(x: eventPort.midX, y: eventPort.midY), to: nil)
        let targetNow = try XCTUnwrap(document.cardFrame(of: login.id))
        let dropNow = document.convert(NSPoint(x: targetNow.midX, y: targetNow.midY), to: nil)
        document.beginPointer(atWindow: from)
        document.movePointer(toWindow: dropNow)
        document.endPointer(atWindow: dropNow)
        let steps = try XCTUnwrap(flowView.flow.event(event)?.steps)
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(flowView.design.action(try XCTUnwrap(steps.last).id), .openPage(target: login.id, style: .push))
    }

    func testClickingAnActionRowSelectsItAndDeleteRemovesIt() throws {
        let (controller, window) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        let url = try XCTUnwrap(flowView.addAction(.goToURL, to: appear.id))
        let row = try XCTUnwrap(document.stepFrame(of: url))
        document.click(at: NSPoint(x: row.midX, y: row.midY))
        XCTAssertEqual(document.selectedID, url)
        XCTAssertEqual(controller.inspectedFlowStep, url)
        XCTAssertTrue(controller.inspectorText.contains("EVENT DETAILS"), controller.inspectorText)
        XCTAssertTrue(controller.inspectorText.contains("Go To URL"), controller.inspectorText)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "\u{7F}",
                                                 charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51))
        document.keyDown(with: key)
        XCTAssertNil(flowView.design.action(url))
        XCTAssertNotNil(flowView.flow.event(appear.id), "The real event stays")
    }

    // MARK: Details

    func testTheDetailsEditAnEventsActions() throws {
        let (controller, _) = try makeStudio(freshDefaults())
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        let event = try XCTUnwrap(flowView.addEvent(to: home.id, kind: "Button"))
        controller.showFlowDetails(event)
        XCTAssertTrue(controller.inspectorText.contains("ACTIONS · 0"), controller.inspectorText)
        XCTAssertNil(controller.inspectorPopUp(identifier: "flow.linkTarget"), "The old link control is gone")
        let kinds = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.kind"))
        XCTAssertFalse(kinds.itemTitles.contains("sheet"))

        // Add actions from the details.
        func add(_ title: String) throws {
            let popUp = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.addAction"))
            popUp.selectItem(withTitle: title)
            popUp.sendAction(popUp.action, to: popUp.target)
        }
        try add("Open Sheet")
        try add("Go To URL")
        try add("Show Alert")
        let ids = try XCTUnwrap(flowView.flow.event(event)?.steps.map(\.id))
        XCTAssertEqual(ids.count, 3)
        XCTAssertTrue(controller.inspectorText.contains("ACTIONS · 3"), controller.inspectorText)
        let sheet = ids[0], url = ids[1], alert = ids[2]

        // The sheet's target, detent and switches.
        let target = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).target"))
        target.selectItem(withTitle: "LoginScreen")
        target.sendAction(target.action, to: target.target)
        let detent = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(sheet).detent"))
        detent.selectItem(withTitle: "Large")
        detent.sendAction(detent.action, to: detent.target)
        let grabber = try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(sheet).grabber"))
        grabber.performClick(nil)
        XCTAssertEqual(flowView.design.action(sheet), .openSheet(target: login.id, detent: .large, grabber: false, swipeToDismiss: true))
        XCTAssertTrue(flowView.flow.transitions.contains { $0.link == sheet && $0.to == login.id })

        // Text parameters.
        let field = try XCTUnwrap(controller.inspectorField(identifier: "flow.step.\(url).url"))
        field.stringValue = "https://example.com/help"
        field.sendAction(field.action, to: field.target)
        XCTAssertEqual(flowView.design.action(url), .goToURL(url: "https://example.com/help"))
        let title = try XCTUnwrap(controller.inspectorField(identifier: "flow.step.\(alert).title"))
        title.stringValue = "Wrong password"
        title.sendAction(title.action, to: title.target)
        XCTAssertEqual(flowView.design.action(alert), .showAlert(title: "Wrong password"))

        // A page's style.
        try add("Open Page")
        let page = try XCTUnwrap(flowView.flow.event(event)?.steps.last?.id)
        let style = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(page).style"))
        style.selectItem(withTitle: "Full screen")
        style.sendAction(style.action, to: style.target)
        XCTAssertEqual(flowView.design.action(page), .openPage(target: nil, style: .fullScreen))

        // Order and removal.
        try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(alert).up")).performClick(nil)
        XCTAssertEqual(flowView.flow.event(event)?.steps.map(\.id), [sheet, alert, url, page])
        try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(sheet).down")).performClick(nil)
        XCTAssertEqual(flowView.flow.event(event)?.steps.map(\.id), [alert, sheet, url, page])
        try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(url).remove")).performClick(nil)
        XCTAssertEqual(flowView.flow.event(event)?.steps.map(\.id), [alert, sheet, page])

        // A real event lists its planned actions too.
        let appear = try XCTUnwrap(home.events.first)
        controller.showFlowDetails(appear.id)
        XCTAssertNotNil(controller.inspectorPopUp(identifier: "flow.addAction"))
        XCTAssertTrue(controller.inspectorText.contains("ACTIONS · 0"), controller.inspectorText)
    }
}
