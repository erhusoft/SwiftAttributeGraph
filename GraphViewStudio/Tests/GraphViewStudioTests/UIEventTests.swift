import XCTest
@testable import GraphViewStudio

/// UI events as triggers: a `Button`'s action, gesture and lifecycle modifiers (`onTapGesture`, `onAppear`, `task`,
/// `refreshable`…) and `@IBAction` methods. Each event closure becomes an `event` node whose calls and conditions are
/// its flow, so the Tree view starts from what the user touches.
@MainActor
final class UIEventTests: XCTestCase {
    private let source = """
    import SwiftUI

    struct LoginView: View {
        @State var email = ""

        var body: some View {
            VStack {
                Button("Sign in") {
                    if validate() { submit() } else { showError() }
                }
                Button(action: { reset() }) { Text("Reset") }
                Text("Help").onTapGesture { reset() }
            }
            .onAppear { load() }
            .task { await refresh() }
            .refreshable { await refresh() }
        }

        func validate() -> Bool { true }
        func submit() {}
        func showError() {}
        func reset() {}
        func load() {}
        func refresh() async {}
        @IBAction func tapped(_ sender: Any) { submit() }
    }
    """

    func testScannerRecordsEachUIEventWithTheCallsInItsClosure() throws {
        let declarations = try SwiftDeclarationScanner.scan(source: source, path: "LoginView.swift")
        let events = declarations.filter { $0.kind == .event }
        XCTAssertEqual(events.map(\.name), ["Button \"Sign in\"", "Button", "onTapGesture", "onAppear", "task", "refreshable"])
        XCTAssertEqual(events.map(\.uiEvent), ["Button", "Button", "onTapGesture", "onAppear", "task", "refreshable"])
        XCTAssertTrue(events.allSatisfy { $0.container == "LoginView" }, "Events belong to the view, so self calls resolve")
        let signIn = events[0]
        XCTAssertEqual(signIn.callSites.map(\.name), ["validate", "submit", "showError"])
        XCTAssertEqual(signIn.conditions.map(\.text), ["validate()"])
        XCTAssertEqual(events[1].callSites.map(\.name), ["reset"], "Button(action:) takes the action closure, not the label")
        // The calls inside an event are not the body's, and the label closure records nothing.
        let body = try XCTUnwrap(declarations.first { $0.name == "body" })
        XCTAssertTrue(body.callSites.isEmpty)
        let tapped = try XCTUnwrap(declarations.first { $0.baseName == "tapped" })
        XCTAssertEqual(tapped.uiEvent, "IBAction")
        XCTAssertNil(try XCTUnwrap(declarations.first { $0.baseName == "submit" }).uiEvent)
    }

    func testGeneratedMapsHaveEventNodesThatCallTheViewsMethods() throws {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/LoginView.swift": source], project: "App")
        let event = try XCTUnwrap(map.nodes.first { $0.name == "Button \"Sign in\"" })
        XCTAssertEqual(map.nodeType(of: event), "event")
        XCTAssertEqual(event.properties?["ui"], ["Button"])
        XCTAssertNotNil(event.line)
        let submit = try XCTUnwrap(map.nodes.first { $0.name == "submit" })
        XCTAssertTrue(map.edges.contains { $0.from == event.id && $0.to == submit.id }, "The event calls submit")
        let view = try XCTUnwrap(map.nodes.first { $0.name == "LoginView" })
        XCTAssertTrue(map.edges.contains { $0.from == view.id && $0.to == event.id }, "The view contains its events")
        let flow = FunctionFlow(lines: try XCTUnwrap(event.properties?[FunctionFlow.property]))
        XCTAssertEqual(flow.actions.first { $0.name == "submit" }?.targets, [submit.id])
        let tapped = try XCTUnwrap(map.nodes.first { $0.name == "tapped" })
        XCTAssertEqual(tapped.properties?["ui"], ["IBAction"])
        XCTAssertTrue(map.resolvedNodeTypes.contains { $0.id == "event" })
    }

    func testTreeListsUIEventsAsTheirOwnCategoryAndOpensThem() throws {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Screens/LoginView.swift": source], project: "App")
        let model = FlowTreeModel()
        model.setMap(map)
        let event = try XCTUnwrap(map.nodes.first { $0.name == "Button \"Sign in\"" })
        let tapped = try XCTUnwrap(map.nodes.first { $0.name == "tapped" })
        XCTAssertEqual(model.category(of: event.id), .uiEvent)
        XCTAssertEqual(model.category(of: tapped.id), .uiEvent)
        XCTAssertEqual(model.qualifiedTitle(of: event.id), "LoginView.Button \"Sign in\"")
        let ui = model.triggerListings.filter { $0.category == .uiEvent }.map(\.title)
        XCTAssertEqual(Set(ui), ["LoginView.Button \"Sign in\"", "LoginView.Button", "LoginView.onTapGesture", "LoginView.onAppear",
                                 "LoginView.task", "LoginView.refreshable", "LoginView.tapped"])
        XCTAssertEqual(TriggerCategory.allCases.firstIndex(of: .uiEvent), 2, "UI events come after system callbacks")

        model.rootID = event.id
        XCTAssertEqual(model.rows.map(\.title), ["Button \"Sign in\"", "if validate()", "validate", "then", "submit", "else", "showError"])
    }
}
