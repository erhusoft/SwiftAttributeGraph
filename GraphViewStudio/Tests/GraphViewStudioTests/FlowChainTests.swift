import AppKit
import XCTest
@testable import GraphViewStudio

/// Chains of planned steps: a Condition runs its Then or its Else branch, a Delay waits before its steps. Steps nest
/// to any depth, and every walk over them is iterative.
@MainActor
final class FlowChainTests: XCTestCase {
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

    private func makeStudio() throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FlowChainTests-\(UUID().uuidString)")!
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

    /// `If isValid { Open Page → target; Wait 0.5 s { Popover → other } } Else { Show Alert }` on a new event.
    private func makeChain(_ design: inout FlowDesign, on screen: String, target: String, other: String)
        -> (event: String, condition: String, page: String, delay: String, popover: String, alert: String) {
        let event = design.addEvent(to: screen, title: "Button \"Sign in\"", kind: "Button")
        let condition = design.add(.condition(expression: "isValid"), into: .init(event: event))
        let page = design.add(.action(.openPage(target: target, style: .push)), into: .init(event: event, parent: condition))
        let delay = design.add(.delay(seconds: 0.5), into: .init(event: event, parent: condition))
        let popover = design.add(.action(.popover(target: other)), into: .init(event: event, parent: delay))
        let alert = design.add(.action(.showAlert(title: "Wrong password")), into: .init(event: event, parent: condition, branch: .otherwise))
        return (event, condition, page, delay, popover, alert)
    }

    // MARK: Model

    func testChainsNestAndRoundTrip() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Login")
        let home = design.addScreen(named: "Home")
        let chain = makeChain(&design, on: screen, target: home, other: screen)
        XCTAssertEqual(design.actions(of: chain.event).map(\.id), [chain.condition], "Only the condition is at the top")
        XCTAssertEqual(design.children(of: .init(event: chain.event, parent: chain.condition)).map(\.id), [chain.page, chain.delay])
        XCTAssertEqual(design.children(of: .init(event: chain.event, parent: chain.condition, branch: .otherwise)).map(\.id), [chain.alert])
        XCTAssertEqual(design.children(of: .init(event: chain.event, parent: chain.delay)).map(\.id), [chain.popover])

        // Where something added "into" a step goes.
        XCTAssertEqual(design.container(into: chain.condition), .init(event: chain.event, parent: chain.condition))
        XCTAssertEqual(design.container(into: FlowDesign.elseID(of: chain.condition)),
                       .init(event: chain.event, parent: chain.condition, branch: .otherwise))
        XCTAssertEqual(design.container(into: chain.delay), .init(event: chain.event, parent: chain.delay))
        XCTAssertEqual(design.container(into: chain.page), .init(event: chain.event, parent: chain.condition), "Next to an action")
        XCTAssertEqual(design.container(into: chain.alert), .init(event: chain.event, parent: chain.condition, branch: .otherwise))
        XCTAssertNil(design.container(into: "nothing"))

        // A delay has no else; a step can't go inside an action or another event's step.
        let inDelayElse = design.add(.action(.dismissPage), into: .init(event: chain.event, parent: chain.delay, branch: .otherwise))
        XCTAssertEqual(design.container(of: inDelayElse), .init(event: chain.event, parent: chain.delay))
        let inAction = design.add(.action(.dismissPage), into: .init(event: chain.event, parent: chain.page))
        XCTAssertEqual(design.container(of: inAction), .init(event: chain.event), "Inside an action: at the top instead")

        // Moving stays within the branch.
        design.move(chain.delay, by: -1)
        XCTAssertEqual(design.children(of: .init(event: chain.event, parent: chain.condition)).map(\.id), [chain.delay, chain.page])
        design.move(chain.alert, by: -5)
        XCTAssertEqual(design.children(of: .init(event: chain.event, parent: chain.condition, branch: .otherwise)).map(\.id), [chain.alert])

        // Editing parameters.
        design.setContent(chain.condition, .condition(expression: "isLoggedIn"))
        design.setContent(chain.delay, .delay(seconds: 2))
        XCTAssertEqual(design.node(chain.condition)?.content, .condition(expression: "isLoggedIn"))
        XCTAssertEqual(design.node(chain.delay)?.content, .delay(seconds: 2))
        design.setContent(chain.page, .delay(seconds: 1))
        XCTAssertEqual(design.action(chain.page), .openPage(target: home, style: .push), "A step keeps its kind")

        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design)), design)

        // Removing a condition removes both branches, however deep.
        design.remove(chain.condition)
        XCTAssertEqual(design.nodes.map(\.id), [inAction])
    }

    // MARK: Flow

    func testChainsBecomeIndentedRowsAndLabeledTransitions() throws {
        let real = UserFlow.build(try makeMap())
        let login = try XCTUnwrap(real.screens.first { $0.name == "LoginScreen" })
        let home = try XCTUnwrap(real.screens.first { $0.name == "HomeScreen" })
        var design = FlowDesign()
        let chain = makeChain(&design, on: login.id, target: home.id, other: login.id)
        let flow = real.applying(design)
        let steps = try XCTUnwrap(flow.event(chain.event)?.steps)
        XCTAssertEqual(steps.map(\.id), [chain.condition, chain.page, chain.delay, chain.popover, FlowDesign.elseID(of: chain.condition), chain.alert])
        XCTAssertEqual(steps.map(\.depth), [0, 1, 1, 2, 0, 1])
        XCTAssertEqual(steps[0].kind, .condition("isValid"))
        XCTAssertEqual(steps[2].kind, .delay(0.5))
        XCTAssertEqual(steps[4].kind, .otherwise(condition: chain.condition))
        XCTAssertEqual(steps.map(\.title), ["If isValid", "Open Page", "Wait 0.5 s", "Popover", "Else", "Show Alert"])
        XCTAssertEqual(steps.map(\.context), [nil, "if isValid", "if isValid", "after 0.5 s", nil, "else"])

        let page = try XCTUnwrap(flow.transitions.first { $0.link == chain.page })
        XCTAssertEqual(page.label, "if isValid · push")
        XCTAssertEqual(page.to, home.id)
        let popover = try XCTUnwrap(flow.transitions.first { $0.link == chain.popover })
        XCTAssertEqual(popover.label, "after 0.5 s · popover")
        XCTAssertTrue(popover.isBack, "To its own screen")
        XCTAssertFalse(flow.transitions.contains { $0.link == chain.alert })

        let layout = UserFlowLayout.layout(flow)
        let rows = try steps.map { try XCTUnwrap(layout.steps[$0.id]) }
        XCTAssertEqual(rows[1].minX - rows[0].minX, UserFlowLayout.stepIndent, accuracy: 0.5)
        XCTAssertEqual(rows[4].minX, rows[0].minX, accuracy: 0.5, "Else is level with its If")
        let generated = try XCTUnwrap(login.events.first?.sourceSteps)
        XCTAssertEqual(generated.count, 2)
        XCTAssertEqual(try XCTUnwrap(layout.cards[login.id]).height,
                       UserFlowLayout.cardHeight(eventCount: 2, stepCount: steps.count + generated.count))
    }

    func testADeepChainEncodesLaysOutDrawsAndLeadsWithoutRecursion() throws {
        let depth = 2000
        var design = FlowDesign()
        let screen = design.addScreen(named: "Start")
        let end = design.addScreen(named: "End")
        let event = design.addEvent(to: screen, title: "Button \"Go\"", kind: "Button")
        var parent: String?
        for level in 0..<depth {
            let content: FlowDesign.Node.Content = level.isMultiple(of: 2) ? .condition(expression: "c\(level)") : .delay(seconds: 1)
            parent = design.add(content, into: .init(event: event, parent: parent))
        }
        let deepest = design.add(.action(.openPage(target: end, style: .push)), into: .init(event: event, parent: parent))

        let decoded = try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design))
        XCTAssertEqual(decoded, design)

        let flow = UserFlow().applying(decoded)
        let steps = try XCTUnwrap(flow.event(event)?.steps)
        XCTAssertEqual(steps.count, depth + 1 + depth / 2, "Every step, and an Else row per condition")
        XCTAssertEqual(steps.first { $0.id == deepest }?.depth, depth)
        let transition = try XCTUnwrap(flow.transitions.first { $0.link == deepest })
        XCTAssertEqual(transition.to, end)
        XCTAssertEqual(transition.label, "after 1 s · push", "The innermost branch names it")

        let layout = UserFlowLayout.layout(flow)
        let card = try XCTUnwrap(layout.cards[screen])
        let row = try XCTUnwrap(layout.steps[deepest])
        XCTAssertTrue(card.contains(row))
        XCTAssertGreaterThan(row.width, 100, "Indentation stops growing past a few levels")

        let view = UserFlowDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.setFlow(flow)
        let frame = try XCTUnwrap(view.stepFrame(of: deepest))
        XCTAssertNotNil(view.portFrame(of: deepest))
        XCTAssertEqual(view.item(at: NSPoint(x: frame.midX, y: frame.midY)), deepest)
        let image = NSImage(size: NSSize(width: 64, height: 64))
        image.lockFocus()
        view.draw(view.bounds)
        image.unlockFocus()

        var removed = design
        removed.remove(try XCTUnwrap(design.actions(of: event).first).id)
        XCTAssertTrue(removed.nodes.isEmpty, "Removing the root removes the whole chain")
    }

    // MARK: Editing

    func testTheLibraryAddsLogicIntoTheSelectedBranch() throws {
        let sections = FlowLibrary.sections(tab: .actions, query: "", collapsed: [])
        XCTAssertEqual(sections.map(\.group.title), ["Navigation", "Other", "Logic"])
        XCTAssertEqual(sections.last?.items.map(\.title), ["Condition", "Delay", "Loop", "Animate"])

        let (controller, _) = try makeStudio()
        let flowView = controller.userFlow
        let library = controller.flowLibrary
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let appear = try XCTUnwrap(home.events.first)
        controller.showFlowDetails(appear.id)
        try XCTUnwrap(library.chip(for: "logic.condition")).performClick(nil)
        let condition = try XCTUnwrap(flowView.flow.event(appear.id)?.steps.first)
        XCTAssertEqual(condition.kind, .condition("condition"))
        XCTAssertEqual(flowView.documentView.selectedID, condition.id, "The condition is selected, so the next step goes inside")

        try XCTUnwrap(library.chip(for: "action.openPage")).performClick(nil)
        let page = try XCTUnwrap(flowView.documentView.selectedID)
        XCTAssertEqual(flowView.design.container(of: page), .init(event: appear.id, parent: condition.id))
        try XCTUnwrap(library.chip(for: "logic.delay")).performClick(nil)
        let delay = try XCTUnwrap(flowView.documentView.selectedID)
        XCTAssertEqual(flowView.design.container(of: delay), .init(event: appear.id, parent: condition.id), "Next to the selected action")
        try XCTUnwrap(library.chip(for: "action.showAlert")).performClick(nil)
        XCTAssertEqual(flowView.design.container(of: try XCTUnwrap(flowView.documentView.selectedID)), .init(event: appear.id, parent: delay))

        // The Else row: a click selects it, and a step goes in the else branch.
        let elseRow = try XCTUnwrap(flowView.documentView.stepFrame(of: FlowDesign.elseID(of: condition.id)))
        flowView.documentView.click(at: NSPoint(x: elseRow.midX, y: elseRow.midY))
        XCTAssertEqual(flowView.documentView.selectedID, FlowDesign.elseID(of: condition.id))
        XCTAssertEqual(controller.inspectedFlowStep, FlowDesign.elseID(of: condition.id))
        try XCTUnwrap(library.chip(for: "action.dismissPage")).performClick(nil)
        XCTAssertEqual(flowView.design.container(of: try XCTUnwrap(flowView.documentView.selectedID)),
                       .init(event: appear.id, parent: condition.id, branch: .otherwise))

        // Delete on the Else row removes nothing; on the condition, all of it.
        flowView.select(FlowDesign.elseID(of: condition.id))
        let before = flowView.design
        flowView.remove(FlowDesign.elseID(of: condition.id))
        XCTAssertEqual(flowView.design, before)
        flowView.remove(condition.id)
        XCTAssertEqual(flowView.flow.event(appear.id)?.steps, [])

        // With a screen selected, a condition goes on a new button.
        controller.showFlowDetails(home.id)
        try XCTUnwrap(library.chip(for: "logic.delay")).performClick(nil)
        let button = try XCTUnwrap(flowView.flow.screen(home.id)?.events.last)
        XCTAssertTrue(button.isPlanned)
        XCTAssertEqual(button.steps.map(\.kind), [.delay(0.5)])
    }

    func testDroppingOntoAConditionOrElseRowAddsIntoThatBranch() throws {
        let (controller, _) = try makeStudio()
        let flowView = controller.userFlow
        let document = flowView.documentView
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let event = try XCTUnwrap(flowView.addEvent(to: home.id, kind: "Button"))
        let condition = try XCTUnwrap(flowView.addLogic(.condition, into: .init(event: event)))
        let alert = try XCTUnwrap(FlowLibrary.item(id: "action.showAlert"))
        let conditionRow = try XCTUnwrap(document.stepFrame(of: condition))
        XCTAssertTrue(document.updateLibraryHover(alert, at: NSPoint(x: conditionRow.midX, y: conditionRow.midY)))
        XCTAssertEqual(document.libraryHover, .step(condition))
        XCTAssertTrue(flowView.drop(alert, at: NSPoint(x: conditionRow.midX, y: conditionRow.midY)))
        XCTAssertEqual(flowView.design.children(of: .init(event: event, parent: condition)).count, 1)

        let elseRow = try XCTUnwrap(document.stepFrame(of: FlowDesign.elseID(of: condition)))
        XCTAssertTrue(flowView.drop(try XCTUnwrap(FlowLibrary.item(id: "logic.delay")), at: NSPoint(x: elseRow.midX, y: elseRow.midY)))
        let delay = try XCTUnwrap(flowView.design.children(of: .init(event: event, parent: condition, branch: .otherwise)).first)
        XCTAssertEqual(delay.content, .delay(seconds: 0.5))

        // On an action inside a branch: next to it, in that branch.
        let inner = try XCTUnwrap(flowView.design.children(of: .init(event: event, parent: condition)).first)
        let innerRow = try XCTUnwrap(document.stepFrame(of: inner.id))
        XCTAssertTrue(document.updateLibraryHover(alert, at: NSPoint(x: innerRow.midX, y: innerRow.midY)))
        XCTAssertEqual(document.libraryHover, .step(condition), "The branch it would join is marked")
        // On the event: at the top.
        let eventRow = try XCTUnwrap(document.eventFrame(of: event))
        XCTAssertTrue(flowView.drop(try XCTUnwrap(FlowLibrary.item(id: "logic.condition")), at: NSPoint(x: eventRow.midX, y: eventRow.midY)))
        XCTAssertEqual(flowView.design.actions(of: event).count, 2)
    }

    func testTheDetailsEditConditionsAndDelays() throws {
        let (controller, _) = try makeStudio()
        let flowView = controller.userFlow
        let home = try XCTUnwrap(flowView.flow.screens.first { $0.name == "HomeScreen" })
        let login = try XCTUnwrap(flowView.flow.screens.first { $0.name == "LoginScreen" })
        var design = flowView.design
        let chain = makeChain(&design, on: home.id, target: login.id, other: home.id)
        flowView.replaceDesign(design)
        controller.showFlowDetails(chain.event)
        let text = controller.inspectorText
        for expected in ["ACTIONS · 5", "If isValid", "  Open Page → LoginScreen · push", "  Wait 0.5 s", "    Popover → HomeScreen", "Else",
                         "  Show Alert · \"Wrong password\""] {
            XCTAssertTrue(text.contains(expected), "Missing \(expected) in:\n\(text)")
        }

        let expression = try XCTUnwrap(controller.inspectorField(identifier: "flow.step.\(chain.condition).expression"))
        expression.stringValue = "user.isSignedIn"
        expression.sendAction(expression.action, to: expression.target)
        XCTAssertEqual(flowView.design.node(chain.condition)?.content, .condition(expression: "user.isSignedIn"))
        let seconds = try XCTUnwrap(controller.inspectorField(identifier: "flow.step.\(chain.delay).seconds"))
        seconds.stringValue = "1.5"
        seconds.sendAction(seconds.action, to: seconds.target)
        XCTAssertEqual(flowView.design.node(chain.delay)?.content, .delay(seconds: 1.5))
        let dynamic = try XCTUnwrap(controller.inspectorField(identifier: "flow.step.\(chain.delay).seconds"))
        dynamic.stringValue = "soon"
        dynamic.sendAction(dynamic.action, to: dynamic.target)
        XCTAssertEqual(flowView.design.node(chain.delay)?.delayExpression, "soon")
        XCTAssertEqual(flowView.design.node(chain.delay)?.content, .delay(seconds: 1.5), "Keep the previous literal as a fallback")

        // Add into the else branch, and into the delay.
        func add(_ title: String, into step: String) throws {
            let popUp = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(step).add"))
            popUp.selectItem(withTitle: title)
            popUp.sendAction(popUp.action, to: popUp.target)
        }
        try add("Go To URL", into: FlowDesign.elseID(of: chain.condition))
        XCTAssertEqual(flowView.design.children(of: .init(event: chain.event, parent: chain.condition, branch: .otherwise)).count, 2)
        try add("Condition", into: chain.delay)
        XCTAssertEqual(flowView.design.children(of: .init(event: chain.event, parent: chain.delay)).map(\.content).last,
                       .condition(expression: "condition"))
        XCTAssertNil(controller.inspectorButton(identifier: "flow.step.\(FlowDesign.elseID(of: chain.condition)).remove"),
                     "Else is part of its condition")

        // Remove the delay: its steps go too.
        try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(chain.delay).remove")).performClick(nil)
        XCTAssertNil(flowView.design.node(chain.popover))
        XCTAssertNotNil(flowView.design.node(chain.page))
    }
}
