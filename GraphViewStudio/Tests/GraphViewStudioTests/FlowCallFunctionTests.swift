import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class FlowCallFunctionTests: XCTestCase {
    private let screenSource = """
        import SwiftUI
        struct HomeScreen: View {
            var body: some View { Button("Reload") { trackReload() } }
        }
        func trackReload() {}
        """

    private let clientSource = """
        struct HTTPClient {
            func fetchTasks() {}
            func fetchTasks(_ limit: Int) {}
            func fetchTasks(_ query: String) {}
        }
        struct CacheClient { func fetchTasks() {} }
        """

    private func makeMap(project: String = "App", client: String? = nil, extra: [String: String] = [:]) throws -> ProjectMap {
        var sources = extra
        sources["Sources/\(project)/Screens/HomeScreen.swift"] = screenSource
        sources["Sources/\(project)/Networking/HTTPClient.swift"] = client ?? clientSource
        return try ProjectMapGenerator.generate(sources: sources, project: project)
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "FlowCallFunctionTests-\(UUID().uuidString)")! }

    private func studio(_ preferences: UserDefaults, map: ProjectMap) throws -> (GraphStudioViewController, NSWindow) {
        let controller = GraphStudioViewController()
        controller.preferences = preferences
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        controller.forceGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        controller.setDetailsVisible(true, animated: false, persist: false)
        try controller.loadProjectMap(map)
        controller.setViewMode(.flow)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    func testCatalogListsQualifiedFunctionsAndDistinguishesOverloads() throws {
        let map = try makeMap(extra: ["Sources/App/Networking/Extra.swift": "extension HTTPClient { func retry() {} }"])
        let catalog = FlowFunctionCatalog(map)
        let fetches = catalog.matching("httpclient.fetchTasks")
        XCTAssertEqual(Set(fetches.map(\.title)), ["HTTPClient.fetchTasks()", "HTTPClient.fetchTasks(_ limit: Int)",
                                                   "HTTPClient.fetchTasks(_ query: String)"])
        XCTAssertEqual(catalog.matching("networking string").map(\.title), ["HTTPClient.fetchTasks(_ query: String)"])
        XCTAssertEqual(catalog.matching("retry").map(\.title), ["HTTPClient.retry()"])
        XCTAssertEqual(catalog.matching("trackreload").map(\.title), ["trackReload()"])
        XCTAssertTrue(catalog.matching("Reload").allSatisfy { !$0.title.contains("Button") })
        for choice in fetches { XCTAssertEqual(catalog.resolve(choice.reference), .available(choice)) }
        let noArguments = try XCTUnwrap(catalog.matching("HTTPClient.fetchTasks()").first)
        let action = FlowAction.callFunction(function: noArguments.reference)
        XCTAssertEqual(action.title(screenName: { _ in nil }, functions: catalog, compact: true), "Call · HTTPClient.fetchTasks()")
    }

    func testTaskFlowSampleProvidesTargetsWithoutRegeneratingTheMap() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sample = try StudioMapDocument.open(at: package.appendingPathComponent("Samples/TaskFlow/taskflow.json"))
        let catalog = FlowFunctionCatalog(sample.map)
        let choice = try XCTUnwrap(catalog.matching("APIClient.send Endpoint").first)
        XCTAssertEqual(choice.title, "APIClient.send(_ endpoint: Endpoint) → T")
        XCTAssertEqual(catalog.resolve(choice.reference), .available(choice))
    }

    func testLibraryQuickAddDropAndInspectorAddToTheSelectedChain() throws {
        let (controller, window) = try studio(defaults(), map: makeMap())
        defer { window.close() }
        let flow = controller.userFlow
        let screen = try XCTUnwrap(flow.flow.screens.first)
        let event = try XCTUnwrap(screen.events.first)
        let sourceRows = event.sourceSteps
        XCTAssertFalse(sourceRows.isEmpty)
        let call = try XCTUnwrap(FlowLibrary.item(id: "action.callFunction"))
        controller.showFlowDetails(event.id)
        try XCTUnwrap(controller.flowLibrary.chip(for: call.id)).performClick(nil)
        let first = try XCTUnwrap(flow.documentView.selectedID)
        XCTAssertEqual(flow.design.action(first), .callFunction(function: nil))
        XCTAssertEqual(flow.quickAddItems(for: first, query: "function"), [call])
        let second = try XCTUnwrap(flow.quickAdd(call))
        XCTAssertEqual(flow.design.actions(of: event.id).map(\.id), [first, second])

        let condition = try XCTUnwrap(flow.addLogic(.condition, into: .init(event: event.id)))
        let otherwise = FlowDesign.elseID(of: condition)
        let row = try XCTUnwrap(flow.documentView.stepFrame(of: otherwise))
        XCTAssertTrue(flow.drop(call, at: NSPoint(x: row.midX, y: row.midY)))
        let dropped = try XCTUnwrap(flow.documentView.selectedID)
        XCTAssertEqual(flow.design.container(of: dropped), .init(event: event.id, parent: condition, branch: .otherwise))

        let add = try XCTUnwrap(controller.inspectorPopUp(identifier: "flow.step.\(condition).add"))
        add.selectItem(withTitle: "Call Function")
        add.sendAction(add.action, to: add.target)
        let fromInspector = try XCTUnwrap(flow.documentView.selectedID)
        XCTAssertEqual(flow.design.container(of: fromInspector), .init(event: event.id, parent: condition))
        XCTAssertEqual(flow.flow.event(event.id)?.sourceSteps, sourceRows)
        XCTAssertTrue(flow.flow.transitions.isEmpty)
        XCTAssertNil(flow.documentView.portFrame(of: first))
    }

    func testInspectorSearchAssignReplaceAndClearFunction() throws {
        let (controller, window) = try studio(defaults(), map: makeMap())
        defer { window.close() }
        let flow = controller.userFlow
        let event = try XCTUnwrap(flow.flow.screens.first?.events.first)
        let step = try XCTUnwrap(flow.addAction(.callFunction, to: event.id))

        func choose(_ query: String, _ title: String) throws -> FlowFunctionReference {
            let button = try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(step).chooseFunction"))
            button.performClick(nil)
            let picker = try XCTUnwrap(controller.flowFunctionPopover?.contentViewController as? FlowFunctionPicker)
            picker.searchField.stringValue = query
            picker.searchField.sendAction(picker.searchField.action, to: picker.searchField.target)
            XCTAssertEqual(picker.results.map(\.title), [title])
            let reference = try XCTUnwrap(picker.results.first?.reference)
            picker.chooseButton.performClick(nil)
            XCTAssertEqual(flow.design.action(step), .callFunction(function: reference))
            XCTAssertTrue(controller.inspectorText.contains(title), controller.inspectorText)
            XCTAssertNotNil(flow.documentView.stepFrame(of: step))
            return reference
        }
        XCTAssertTrue(controller.inspectorText.contains("Planning only"))
        _ = try choose("HTTPClient.fetchTasks string", "HTTPClient.fetchTasks(_ query: String)")
        _ = try choose("cacheclient", "CacheClient.fetchTasks()")
        try XCTUnwrap(controller.inspectorButton(identifier: "flow.step.\(step).clearFunction")).performClick(nil)
        XCTAssertEqual(flow.design.action(step), .callFunction(function: nil))
        XCTAssertFalse(controller.inspectorText.contains("CacheClient.fetchTasks()"))
    }

    func testDesignPersistsAcrossRegenerationWithoutFallingBackToAnotherFunction() throws {
        let prefs = defaults()
        let initial = try makeMap()
        let (controller, window) = try studio(prefs, map: initial)
        defer { window.close() }
        let flow = controller.userFlow
        let event = try XCTUnwrap(flow.flow.screens.first?.events.first)
        let target = try XCTUnwrap(flow.flow.functions.matching("HTTPClient.fetchTasks()").first)
        let step = try XCTUnwrap(flow.addAction(.callFunction(function: target.reference), to: event.id))

        try controller.loadProjectMap(makeMap(client: "\n\n" + clientSource))
        let relocated = try XCTUnwrap(flow.flow.functions.matching("HTTPClient.fetchTasks()").first)
        XCTAssertNotEqual(target.id, relocated.id)
        XCTAssertEqual(flow.flow.functions.resolve(target.reference), .available(relocated))
        XCTAssertEqual(flow.design.action(step), .callFunction(function: target.reference))

        let changed = try makeMap(client: "struct HTTPClient { func fetchTasks(_ limit: Int) {} }", extra: [
            "Sources/App/Other/HTTPClient.swift": "struct HTTPClient { func fetchTasks() {} }"
        ])
        try controller.loadProjectMap(changed)
        controller.showFlowDetails(step)
        XCTAssertEqual(flow.flow.functions.resolve(target.reference), .missing)
        XCTAssertTrue(controller.inspectorText.contains("Function unavailable"), controller.inspectorText)
        let (reopened, reopenedWindow) = try studio(prefs, map: changed)
        defer { reopenedWindow.close() }
        XCTAssertEqual(reopened.userFlow.design.action(step), .callFunction(function: target.reference))
        let (different, differentWindow) = try studio(prefs, map: makeMap(project: "Other"))
        defer { differentWindow.close() }
        XCTAssertNil(different.userFlow.design.action(step))
    }

    func testPrefabsUsePortableSignaturesAndRequireAUniqueMatch() throws {
        let original = UserFlow.build(try makeMap())
        let event = try XCTUnwrap(original.screens.first?.events.first?.id)
        let target = try XCTUnwrap(original.functions.matching("HTTPClient.fetchTasks int").first)
        var design = FlowDesign()
        let originalStep = design.addAction(.callFunction(function: target.reference), to: event)
        let captured = try XCTUnwrap(FlowPrefab.capture(event, named: "Fetch", flow: original, design: design))
        let data = try JSONEncoder().encode(captured)
        let prefab = try JSONDecoder().decode(FlowPrefab.self, from: data)
        XCTAssertEqual(prefab.events.first?.nodes.first?.content, .action(.callFunction(function: target.reference.portable)))
        let otherPath = "Sources/Different/Other/HTTPClient.swift"
        let duplicate = "struct HTTPClient { func fetchTasks(_ limit: Int) {} }"
        let available = UserFlow.build(try makeMap(project: "Different"))
        let missing = UserFlow.build(try makeMap(project: "Different", client: ""))
        let ambiguous = UserFlow.build(try makeMap(project: "Different", extra: [otherPath: duplicate]))
        for flow in [available, missing, ambiguous] {
            let host = try XCTUnwrap(flow.screens.first?.id)
            let inserted = try XCTUnwrap(design.insertPrefab(prefab, on: host, screens: flow.screens, functions: flow.functions))
            let step = try XCTUnwrap(design.actions(of: inserted).first)
            XCTAssertNotEqual(step.id, originalStep)
            let reference = try XCTUnwrap(step.action?.function)
            switch flow.functions.resolve(reference) {
            case .available(let choice):
                XCTAssertEqual(flow, available)
                XCTAssertEqual(reference, choice.reference)
                XCTAssertNotEqual(reference, target.reference)
            case .missing: XCTAssertEqual(flow, missing)
            case .ambiguous: XCTAssertEqual(flow, ambiguous)
            }
            XCTAssertEqual(reference.signature, target.reference.signature)
        }
    }

    func testIndistinguishableDeclarationsInOneFileHaveNoAutomaticMatch() throws {
        let source = """
            struct HTTPClient {
                #if os(macOS)
                func fetchTasks() {}
                #else
                func fetchTasks() {}
                #endif
            }
            """
        let catalog = FlowFunctionCatalog(try makeMap(client: source))
        let duplicates = catalog.matching("HTTPClient.fetchTasks")
        XCTAssertEqual(duplicates.count, 2)
        XCTAssertNotEqual(duplicates.first?.location, duplicates.last?.location)
        for duplicate in duplicates { XCTAssertEqual(catalog.resolve(duplicate.reference), .ambiguous) }
    }
}
