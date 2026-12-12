import AppKit
import XCTest
@testable import GraphViewStudio

/// The sidebar in Tree mode: triggers grouped by category instead of the Nodes outline.
@MainActor
final class TriggerSidebarTests: XCTestCase {
    private let app = """
    struct App {
        func launch() {
            start()
            if signedIn() {
                showHome()
            } else {
                showLogin()
            }
        }
        func start() { prepare() }
        func prepare() {}
        func signedIn() -> Bool { true }
        func showHome() { load() }
        func showLogin() {}
        func load() {}
        func onTap() { showHome() }
        func didReceive(_ note: String) { load() }
    }
    """

    private let sync = """
    struct Sync {
        func performBackgroundRefresh() {
            if enabled() {
                push()
            }
        }
        func enabled() -> Bool { true }
        func push() {}
        func exportAll() { push() }
    }
    """

    private let allTriggers = ["App.launch", "App.didReceive", "Sync.performBackgroundRefresh", "Sync.exportAll", "App.onTap"]

    private func makeStudio() throws -> (GraphStudioViewController, NSWindow, ProjectMap) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "TriggerSidebarTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        controller.setNavigationVisible(true, animated: false, persist: false)
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/App.swift": app, "Sources/App/Sync/Sync.swift": sync],
                                                   project: "App")
        try controller.loadProjectMap(map)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window, map)
    }

    private func id(_ name: String, in map: ProjectMap) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name && $0.kind == .function }).id
    }

    private func navigatorTable(_ controller: GraphStudioViewController) throws -> NSTableView {
        var pending = [controller.splitView.subviews[0]]
        while let view = pending.popLast() {
            if let table = view as? NSTableView { return table }
            pending.append(contentsOf: view.subviews)
        }
        throw XCTSkip("No navigator table")
    }

    private func sidebarView<T: NSView>(_ controller: GraphStudioViewController, id: String, as type: T.Type) -> T? {
        var pending = [controller.splitView.subviews[0]]
        while let view = pending.popLast() {
            if view.identifier?.rawValue == id, let match = view as? T { return match }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    private func texts(in view: NSView) -> [String] {
        var result: [String] = []
        var pending = [view]
        while let next = pending.popLast() {
            if let field = next as? NSTextField, !field.stringValue.isEmpty { result.append(field.stringValue) }
            if let button = next as? NSButton, !button.title.isEmpty { result.append(button.title) }
            pending.append(contentsOf: next.subviews.reversed())
        }
        return result
    }

    func testTreeModeListsTriggersByCategoryAndOtherModesKeepTheNodes() throws {
        let (controller, _, _) = try makeStudio()
        let modules = controller.navigatorModules
        XCTAssertTrue(modules.contains("Core") && modules.contains("Sync"), "\(modules)")
        XCTAssertEqual(controller.navigatorTriggerSections, [])
        XCTAssertEqual(controller.navigatorTriggerTitles, [])

        controller.setViewMode(.tree)
        XCTAssertEqual(controller.navigatorTriggerSections, ["Entry points", "System & callbacks", "Unreferenced"])
        XCTAssertEqual(controller.navigatorTriggerTitles, allTriggers)
        XCTAssertEqual(controller.navigatorModules, [], "No module groups of nodes in Tree mode")
        XCTAssertEqual(controller.navigatorNodeTitles, [])
        let table = try navigatorTable(controller)
        XCTAssertEqual(table.numberOfRows, 8)
        XCTAssertFalse(controller.tableView(table, shouldSelectRow: 0), "Category headers are not selectable")
        XCTAssertTrue(controller.tableView(table, shouldSelectRow: 1))
        let header = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: 2) as? NSButton)
        XCTAssertEqual(header.title, "System & callbacks (2)")
        let cell = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: 1))
        let cellText = texts(in: cell).joined(separator: " | ")
        XCTAssertTrue(cellText.contains("App.launch"), cellText)
        XCTAssertTrue(cellText.contains("Core"), cellText)
        XCTAssertTrue(cellText.contains("◆ 1"), cellText)
        XCTAssertTrue(cellText.contains("→ 4"), cellText)
        XCTAssertTrue(cell.toolTip?.contains("1 condition, 4 actions") == true, cell.toolTip ?? "")
        XCTAssertEqual(sidebarView(controller, id: "nodesSection", as: NSButton.self)?.title, "Triggers")

        // Leaving Tree mode brings the Nodes outline back as it was.
        controller.setViewMode(.memory)
        XCTAssertEqual(controller.navigatorModules, modules)
        XCTAssertEqual(controller.navigatorTriggerTitles, [])
        XCTAssertEqual(sidebarView(controller, id: "nodesSection", as: NSButton.self)?.title, "Nodes")
        controller.setViewMode(.global)
        XCTAssertEqual(controller.navigatorModules, modules)
    }

    func testSearchAndModuleTagsFilterTriggers() throws {
        let (controller, _, _) = try makeStudio()
        controller.setViewMode(.tree)
        controller.search("sync.")
        XCTAssertEqual(controller.navigatorTriggerTitles, ["Sync.performBackgroundRefresh", "Sync.exportAll"])
        XCTAssertEqual(controller.navigatorTriggerSections, ["System & callbacks", "Unreferenced"])
        controller.search("")
        XCTAssertEqual(controller.navigatorTriggerTitles, allTriggers)

        controller.setModuleVisible("Sync", visible: false)
        XCTAssertEqual(controller.navigatorTriggerTitles, ["App.launch", "App.didReceive", "App.onTap"], "A hidden module hides its triggers")
        controller.toggleNavigatorTriggerCategory(.systemCallback)
        XCTAssertEqual(controller.navigatorTriggerTitles, ["App.launch", "App.onTap"])
        XCTAssertEqual(controller.navigatorTriggerSections, ["Entry points", "System & callbacks", "Unreferenced"],
                       "A closed category keeps its header")

        // The header itself opens it again.
        let table = try navigatorTable(controller)
        let header = try XCTUnwrap(controller.tableView(table, viewFor: table.tableColumns.first, row: 2) as? NSButton)
        XCTAssertEqual(header.title, "System & callbacks (1)")
        header.performClick(nil)
        XCTAssertEqual(controller.navigatorTriggerTitles, ["App.launch", "App.didReceive", "App.onTap"])
        controller.setModuleVisible("Sync", visible: true)
        XCTAssertEqual(controller.navigatorTriggerTitles, allTriggers)
    }

    func testClickingATriggerRootsTheTreeAndTheTriggerMenuStaysInSync() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("launch", in: map))
        XCTAssertEqual(controller.navigatorSelectedTriggerID, try id("launch", in: map), "The root trigger is selected in the sidebar")

        let table = try navigatorTable(controller)
        // Rows: Entry points, launch, System & callbacks, didReceive, performBackgroundRefresh, …
        table.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
        let refresh = try id("performBackgroundRefresh", in: map)
        XCTAssertEqual(controller.flowTree.model.rootID, refresh)
        XCTAssertEqual(controller.flowTree.treeView.selectedRowID, "root")
        XCTAssertEqual(controller.canvas.selectedNodeID, refresh)
        XCTAssertEqual(controller.flowTree.selectedTriggerTitle, "performBackgroundRefresh", "The Trigger menu follows")
        XCTAssertEqual(controller.navigatorSelectedTriggerID, refresh)

        // The Trigger menu still picks a root, and the sidebar follows it.
        let onTap = try XCTUnwrap(controller.flowTree.triggerTitles.firstIndex(of: "onTap"))
        controller.flowTree.selectTrigger(at: onTap)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("onTap", in: map))
        XCTAssertEqual(controller.navigatorSelectedTriggerID, try id("onTap", in: map))

        // Selecting a row inside the tree keeps the root, and the sidebar keeps the trigger.
        let showHome = try XCTUnwrap(controller.flowTree.model.rows.first { $0.title == "showHome" })
        controller.flowTree.treeView.selectRow(showHome.id)
        XCTAssertEqual(controller.canvas.selectedNodeID, try id("showHome", in: map))
        XCTAssertEqual(controller.navigatorSelectedTriggerID, try id("onTap", in: map))

        // Enter in the search field roots the tree at the first match.
        controller.search("export")
        controller.commitSearch()
        XCTAssertEqual(controller.flowTree.model.rootID, try id("exportAll", in: map))
    }
}
