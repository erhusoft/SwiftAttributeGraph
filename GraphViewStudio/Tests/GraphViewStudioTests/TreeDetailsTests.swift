import AppKit
import XCTest
@testable import GraphViewStudio

/// In Tree mode the details describe the selected row: a trigger, a condition, a branch, a call, a possible target
/// of an ambiguous call or a recursion.
@MainActor
final class TreeDetailsTests: XCTestCase {
    private let app = """
    struct App {
        /// Starts the app.
        func launch(value: Int) {
            start()
            if signedIn() {
                showHome(animated: true)
            } else {
                showLogin()
            }
            notify(value)
            print("done")
        }
        /// Prepares the services.
        func start() { prepare() }
        func prepare() {}
        func signedIn() -> Bool { true }
        /// Shows the home screen.
        func showHome(animated: Bool) -> Bool {
            load()
            return true
        }
        func showLogin() {}
        func load() { load() }
    }
    func notify(_ value: Int) {}
    """

    private let sync = """
    func notify(_ value: String) {}
    """

    private var runs: [[String]] = []

    /// A studio with the map opened from a file, so it is editable and shows the appearance controls.
    private func makeStudio() throws -> (GraphStudioViewController, NSWindow, ProjectMap) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "TreeDetailsTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        var map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/App.swift": app, "Sources/App/Sync/Sync.swift": sync],
                                                   project: "App")
        map.sourceDirectory = "/Code/App/Sources/App"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TreeDetailsTests-\(UUID().uuidString).json")
        try JSONEncoder().encode(map).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try controller.openMap(at: url)
        controller.sourceOpener.run = { [weak self] in self?.runs.append($0) }
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window, try XCTUnwrap(controller.document?.map))
    }

    private func id(_ name: String, in map: ProjectMap, path: String? = nil) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name && $0.kind == .function && (path == nil || $0.path == path) }).id
    }

    private func row(_ controller: GraphStudioViewController, _ kind: FlowTreeRow.Kind, _ title: String) throws -> FlowTreeRow {
        try XCTUnwrap(controller.flowTree.model.rows.first { $0.kind == kind && $0.title == title }, "\(kind) \(title)")
    }

    private func hasAppearanceControls(_ controller: GraphStudioViewController) -> Bool {
        var pending: [NSView] = [controller.detailCard]
        while let view = pending.popLast() {
            if view.identifier?.rawValue == "color:#3478F6" { return true }
            pending.append(contentsOf: view.subviews)
        }
        return false
    }

    private func assertContains(_ text: String, _ parts: [String], file: StaticString = #filePath, line: UInt = #line) {
        for part in parts where !text.contains(part) {
            XCTFail("Missing “\(part)” in:\n\(text)", file: file, line: line)
        }
    }

    func testTriggerDetailsSayWhatItIsWhereItIsAndWhatItReaches() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        XCTAssertEqual(controller.flowTree.treeView.selectedRowID, "root")
        XCTAssertTrue(controller.isDetailCardVisible)
        let text = controller.detailCard.text
        assertContains(text, ["App.launch", "Trigger", "Entry points", "An entry point: the app starts here.",
                              "Sources/App/Core/App.swift:3", "1 condition, 6 actions",
                              "Reaches 8 functions in 2 modules: Core, Sync", "Starts the app."])
        XCTAssertTrue(hasAppearanceControls(controller), "A trigger stands for a map node")
        XCTAssertNotNil(controller.inspectorButton(titled: "Open in Xcode"))
        XCTAssertEqual(controller.inspectedNodeID, try id("launch", in: map))

        // The details panel shows the same.
        controller.setDetailsVisible(true, animated: false, persist: false)
        XCTAssertFalse(controller.isDetailCardVisible)
        assertContains(controller.inspectorText, ["App.launch", "An entry point: the app starts here.", "1 condition, 6 actions"])
    }

    func testConditionDetailsListItsBranchesAndTheCallsInItsTest() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        let selectedBefore = controller.canvas.selectedNodeID
        let condition = try row(controller, .condition, "if signedIn()")
        controller.flowTree.treeView.selectRow(condition.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        let text = controller.detailCard.text
        assertContains(text, ["Condition", "signedIn()", "if statement", "Line 5 in App.launch",
                              "Branches · 2", "then", "When the condition holds · 1 action", "else", "Otherwise · 1 action",
                              "Calls in the condition · 1", "signedIn", "L5"])
        XCTAssertFalse(hasAppearanceControls(controller), "A condition is no map node")
        XCTAssertNil(controller.inspectorButton(titled: "Open in Xcode"))
        XCTAssertEqual(controller.canvas.selectedNodeID, selectedBefore, "The selection in the map stays")
        XCTAssertNil(controller.inspectedNodeID)
        _ = map
    }

    func testBranchDetailsSayWhatItMeansAndListItsActions() throws {
        let (controller, _, _) = try makeStudio()
        controller.setViewMode(.tree)
        let branch = try row(controller, .branch, "else")
        controller.flowTree.treeView.selectRow(branch.id)
        let text = controller.detailCard.text
        assertContains(text, ["Branch", "else", "Otherwise", "Of if signedIn() at line 5 in App.launch", "Actions · 1", "showLogin", "L8"])
        XCTAssertFalse(hasAppearanceControls(controller))
    }

    func testActionDetailsShowTheCalledFunctionAndCanReRootTheTree() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        let call = try row(controller, .action, "showHome")
        controller.flowTree.treeView.selectRow(call.id)
        let text = controller.detailCard.text
        assertContains(text, ["App.showHome", "Action", "Called at line 6 in App.launch", "Inputs:", "animated: Bool", "Output: Bool",
                              "Shows the home screen.", "Core"])
        XCTAssertTrue(hasAppearanceControls(controller), "A resolved call stands for a map node")
        XCTAssertEqual(controller.inspectedNodeID, try id("showHome", in: map))

        try XCTUnwrap(controller.inspectorButton(titled: "Open in Xcode")).performClick(nil)
        XCTAssertEqual(runs.last, ["--line", "18", "/Code/App/Sources/App/Core/App.swift"], "Opens the called function")

        try XCTUnwrap(controller.inspectorButton(titled: "Show as root")).performClick(nil)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("showHome", in: map))
        XCTAssertEqual(controller.flowTree.treeView.selectedRowID, "root")
        assertContains(controller.detailCard.text, ["App.showHome", "Trigger", "The root of the tree"])
    }

    func testAnAmbiguousCallListsItsPossibleTargetsAndEachTargetIsDescribed() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        let call = try row(controller, .action, "notify")
        XCTAssertNil(call.nodeID, "notify(value) may reach either notify")
        controller.flowTree.treeView.selectRow(call.id)
        assertContains(controller.detailCard.text, ["notify", "Called at line 10 in App.launch", "Possible targets · 2",
                                                    "The call is ambiguous", "Core", "Sync"])
        XCTAssertNil(controller.inspectorButton(titled: "Show as root"))
        XCTAssertFalse(hasAppearanceControls(controller))

        controller.flowTree.treeView.toggleRow(call.id)
        let candidate = try XCTUnwrap(controller.flowTree.model.rows.first { $0.kind == .candidate && $0.module == "Sync" })
        controller.flowTree.treeView.selectRow(candidate.id)
        assertContains(controller.detailCard.text, ["notify", "Possible target", "One of the functions an ambiguous call may reach",
                                                    "Inputs:", "_ value: String"])
        XCTAssertTrue(hasAppearanceControls(controller))
        XCTAssertNotNil(controller.inspectorButton(titled: "Show as root"))
        XCTAssertEqual(controller.inspectedNodeID, try id("notify", in: map, path: "Sources/App/Sync/Sync.swift"))

        let outside = try row(controller, .action, "print")
        controller.flowTree.treeView.selectRow(outside.id)
        assertContains(controller.detailCard.text, ["print", "Called at line 11 in App.launch", "outside the project"])
    }

    func testRecursionDetailsNameTheFunctionItGoesBackTo() throws {
        let (controller, _, _) = try makeStudio()
        controller.setViewMode(.tree)
        controller.flowTree.treeView.toggleRow(try row(controller, .action, "showHome").id)
        controller.flowTree.treeView.toggleRow(try row(controller, .action, "load").id)
        let recursion = try XCTUnwrap(controller.flowTree.model.rows.first { $0.kind == .recursion })
        controller.flowTree.treeView.selectRow(recursion.id)
        assertContains(controller.detailCard.text, ["Recursion", "Calls back into App.load", "already open above", "Line 23 in App.load"])
        XCTAssertFalse(hasAppearanceControls(controller))
    }

    func testOtherModesKeepTheNodeInspector() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        controller.flowTree.treeView.selectRow(try row(controller, .condition, "if signedIn()").id)
        XCTAssertTrue(controller.detailCard.text.contains("Branches"))

        controller.setViewMode(.global)
        controller.forceGraph.onNodeSelected?(try id("showHome", in: map))
        let text = controller.detailCard.text
        assertContains(text, ["showHome", "Shows the home screen.", "Possible calls", "Name-based candidates, not confirmed call targets."])
        XCTAssertFalse(text.contains("Called at line"), text)
        XCTAssertFalse(text.contains("Branches"), text)
        XCTAssertTrue(hasAppearanceControls(controller))
    }
}
