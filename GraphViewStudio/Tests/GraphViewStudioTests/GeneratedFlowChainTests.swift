import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class GeneratedFlowChainTests: XCTestCase {
    private let source = """
    import SwiftUI

    struct LoginScreen: View {
        var body: some View {
            Button("Continue") { run() }
        }

        func run() {
            if isReady() {
                verify()
                Router.open(HomeScreen())
            } else {
                report()
            }
        }

        func isReady() -> Bool { true }
        func verify() {
            guard mayWait() else { report(); return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            try? await Task.sleep(for: .milliseconds(250))
            try? await Task.sleep(for: .seconds(1.5))
            Thread.sleep(forTimeInterval: 3)
            try? await Task.sleep(nanoseconds: interval())
            Timer.sleep(nanoseconds: 2)
        }
        func mayWait() -> Bool { true }
        func interval() -> UInt64 { 100 }
        func report() {}
    }

    struct HomeScreen: View {
        var body: some View { Text("Home") }
    }

    enum Router { static func open(_ screen: HomeScreen) {} }
    """

    private func makeMap() throws -> ProjectMap {
        try ProjectMapGenerator.generate(sources: ["Sources/Demo/LoginScreen.swift": source], project: "Demo")
    }

    func testSourceChainsIncludeCallsAndBranchesFromResolvedHelpers() throws {
        let map = try makeMap()
        let flow = UserFlow.build(map)
        let event = try XCTUnwrap(flow.screens.first { $0.name == "LoginScreen" }?.events.first)
        let titles = event.sourceSteps.map(\.title)
        XCTAssertEqual(titles, [
            "run", "If isReady()", "Test", "isReady", "verify", "Guard mayWait()", "Test", "mayWait", "Else", "report",
            "Wait 0.5 s", "Wait 0.25 s", "Wait 1.5 s", "Wait 3 s", "interval", "Wait · Task.sleep(nanoseconds: interval())",
            "Timer.sleep", "HomeScreen", "Router.open", "Else", "report",
        ])
        XCTAssertEqual(event.sourceSteps.map(\.depth), [0, 1, 2, 3, 2, 3, 4, 5, 3, 4, 3, 3, 3, 3, 3, 3, 3, 2, 2, 1, 2])
        XCTAssertEqual(flow.transitions.count, 1)
        XCTAssertNil(flow.transitions.first?.link)
        XCTAssertEqual(flow.transitions.first.map { flow.screen($0.to)?.name }, "HomeScreen")
        let roundTripped = try JSONDecoder().decode(ProjectMap.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(UserFlow.build(roundTripped), flow)
        XCTAssertEqual(Set(event.sourceSteps.map(\.id)).count, titles.count)
    }

    func testGeneratedAndPlannedStepsKeepTheirOwnIdentityInFlow() throws {
        let flow = UserFlow.build(try makeMap())
        let event = try XCTUnwrap(flow.screens.first { $0.name == "LoginScreen" }?.events.first)
        let first = try XCTUnwrap(event.sourceSteps.first)
        XCTAssertFalse(FlowDesign.isPlanned(first.id))
        var design = FlowDesign()
        let alert = design.addAction(.showAlert(title: "Planned alert"), to: event.id)
        let combined = flow.applying(design)
        XCTAssertEqual(combined.event(event.id)?.sourceSteps, event.sourceSteps)
        XCTAssertEqual(combined.event(event.id)?.steps.map(\.id), [alert])
        XCTAssertEqual(combined.step(first.id), first)
        XCTAssertEqual(combined.transitions, flow.transitions)
        let rows = UserFlowLayout.layout(combined).steps
        XCTAssertLessThan(try XCTUnwrap(rows[first.id]).minY, try XCTUnwrap(rows[alert]).minY)
        XCTAssertNil(design.node(first.id))
    }

    func testLegacyFlowLinesStillProduceActionsAndWaitsNeedEvidence() throws {
        let legacy = [
            "?\tif\t1:1\t-\tthen\u{1F}else\tready",
            "!\tsleep\t2:5\t0.0\t",
            "!\topen\t4:5\t0.1\t",
        ]
        let steps = SourceFlowChains { $0 == "event" ? FunctionFlow(lines: legacy) : nil }.steps(for: "event")
        XCTAssertEqual(steps.map(\.title), ["If ready", "sleep", "Else", "open"])
    }

    func testDeepCallChainKeepsCyclesAndSharedBodiesFinite() {
        func flow(calling names: [String]) -> FunctionFlow {
            FunctionFlow(conditions: [], actions: names.enumerated().map { index, name in
                .init(name: name, line: index + 1, column: 1, parent: nil, targets: [name])
            })
        }
        let depth = 4_000
        var calls: [String: Set<String>] = ["event": ["f0"]]
        var bodies = ["event": flow(calling: ["f0", "f0"])]
        for index in 0..<depth {
            let name = "f\(index)", next = index + 1 == depth ? "f0" : "f\(index + 1)"
            calls[name] = [next]
            bodies[name] = flow(calling: [next])
        }
        let steps = SourceFlowChains(calls: calls) { bodies[$0] }.steps(for: "event")
        XCTAssertEqual(steps.count, depth + 2)
        XCTAssertEqual(steps[depth].title, "f0", "The recursive call itself is visible")
        XCTAssertEqual(steps[depth].depth, depth)
        XCTAssertEqual(steps.last?.title, "f0", "The second call site is visible without copying the body again")
        XCTAssertEqual(steps.last?.depth, 0)
        XCTAssertEqual(Set(steps.map(\.id)).count, steps.count)
    }

    func testAmbiguousOrUncorroboratedCallsStayAtTheirCallSites() {
        let event = FunctionFlow(conditions: [], actions: [
            .init(name: "ambiguous", line: 1, column: 1, parent: nil, targets: ["a", "b"]),
            .init(name: "unlinked", line: 2, column: 1, parent: nil, targets: ["a"]),
        ])
        let helper = FunctionFlow(conditions: [], actions: [
            .init(name: "helperBody", line: 1, column: 1, parent: nil, targets: []),
        ])
        let bodies = ["event": event, "a": helper, "b": helper]
        let steps = SourceFlowChains(calls: ["event": ["b"]]) { bodies[$0] }.steps(for: "event")
        XCTAssertEqual(steps.map(\.title), ["ambiguous", "unlinked"])
    }

    func testProjectDefinedSleepIsAnAction() throws {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/Demo/CustomTask.swift": """
            import SwiftUI
            struct DemoScreen: View {
                var body: some View { Button("Run") { Task.sleep(nanoseconds: 10) } }
                enum Task {
                    static func sleep(nanoseconds: UInt64) { log() }
                    static func log() {}
                }
            }
            """], project: "Demo")
        let event = try XCTUnwrap(UserFlow.build(map).screens.first?.events.first)
        XCTAssertEqual(event.sourceSteps.map(\.title), ["Task.sleep", "log"])
    }

    func testSourceRowsAreReadOnlyAndPrefabCapturesOnlyTheDesign() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "GeneratedFlowChainTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        try controller.loadProjectMap(try makeMap())
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()

        let view = controller.userFlow
        let event = try XCTUnwrap(view.flow.screens.first { $0.name == "LoginScreen" }?.events.first)
        let wait = try XCTUnwrap(event.sourceSteps.first { $0.title == "Wait 0.5 s" })
        XCTAssertFalse(view.documentView.showsSourceSteps(of: event.id), "Long chains start collapsed")
        XCTAssertNil(view.documentView.stepFrame(of: wait.id))
        let disclosure = try XCTUnwrap(view.documentView.sourceDisclosureFrame(of: event.id))
        view.documentView.click(at: NSPoint(x: disclosure.midX, y: disclosure.midY))
        XCTAssertTrue(view.documentView.showsSourceSteps(of: event.id))
        let row = try XCTUnwrap(view.documentView.stepFrame(of: wait.id))
        view.documentView.click(at: NSPoint(x: row.midX, y: row.midY))
        XCTAssertEqual(view.documentView.selectedID, wait.id)
        XCTAssertEqual(controller.canvas.selectedNodeID, event.id)
        XCTAssertTrue(controller.inspectorText.contains("STEPS FROM CODE"))
        XCTAssertTrue(controller.inspectorText.contains("Wait 0.5 s  (selected)"))
        XCTAssertNil(controller.inspectorField(identifier: "flow.step.\(wait.id).seconds"))
        XCTAssertNil(view.documentView.portFrame(of: wait.id))

        let alert = try XCTUnwrap(FlowLibrary.item(id: "action.showAlert"))
        let planned = try XCTUnwrap(view.quickAdd(alert))
        XCTAssertEqual(view.design.actions(of: event.id).map(\.id), [planned])
        XCTAssertEqual(view.flow.event(event.id)?.sourceSteps, event.sourceSteps)
        XCTAssertTrue(view.documentView.showsSourceSteps(of: event.id), "Editing preserves the disclosure")
        view.select(wait.id)
        view.documentView.toggleSourceSteps(of: event.id)
        XCTAssertEqual(view.documentView.selectedID, event.id, "Closing code moves a hidden selection to its trigger")
        XCTAssertNil(view.documentView.stepFrame(of: wait.id))
        XCTAssertNotNil(view.documentView.stepFrame(of: planned), "Collapsing code keeps the design visible")
        XCTAssertTrue(try XCTUnwrap(view.contextMenu(for: event.id)).items.contains { $0.title == "Save as prefab…" })
        let prefab = try XCTUnwrap(view.savePrefab(from: event.id, named: "Continue"))
        XCTAssertEqual(prefab.events.first?.nodes.map(\.id), [planned])
    }
}
