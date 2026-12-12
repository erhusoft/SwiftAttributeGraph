import AppKit
import XCTest
@testable import GraphViewStudio

/// The Tree view in the studio: its toolbar tab, its root, and how its rows open, close and select.
@MainActor
final class FlowTreeViewTests: XCTestCase {
    private let source = """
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
        func showHome() {
            guard ready() else { return }
            load()
        }
        func showLogin() {}
        func ready() -> Bool { true }
        func load() {}
        func onTap() { showHome() }
    }
    """

    private func makeStudio() throws -> (GraphStudioViewController, NSWindow, ProjectMap) {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FlowTreeViewTests-\(UUID().uuidString)")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1400, height: 850))
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/App.swift": source], project: "App")
        try controller.loadProjectMap(map)
        window.contentView?.layoutSubtreeIfNeeded()
        return (controller, window, map)
    }

    private func id(_ name: String, in map: ProjectMap) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name && $0.kind == .function }).id
    }

    func testTreeTabShowsTheTreeRootedAtTheAppsEntryPoint() throws {
        let (controller, window, map) = try makeStudio()
        var pending: [NSView] = [controller.modeToolbar]
        var tabs: [String: StudioTitlebarButton] = [:]
        while let view = pending.popLast() {
            if let button = view as? StudioTitlebarButton { tabs[button.title] = button }
            pending.append(contentsOf: view.subviews)
        }
        try XCTUnwrap(tabs["Tree"]).performClick(nil)
        XCTAssertEqual(controller.viewMode, .tree)
        XCTAssertFalse(controller.flowTree.isHidden)
        XCTAssertTrue(controller.forceGraph.isHidden)
        XCTAssertTrue(controller.memoryGraph.isHidden)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("launch", in: map), "launch is the entry point")
        XCTAssertTrue(window.firstResponder === controller.flowTree.focusView)
        XCTAssertEqual(controller.flowTree.triggerTitles, ["launch", "onTap"])

        // The trigger menu picks another root.
        controller.flowTree.selectTrigger(at: 1)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("onTap", in: map))

        try XCTUnwrap(tabs["Memory"]).performClick(nil)
        XCTAssertTrue(controller.flowTree.isHidden)
        XCTAssertFalse(controller.memoryGraph.isHidden)
    }

    func testSelectingANodeElsewhereReRootsAndSelectingARowKeepsTheRoot() throws {
        let (controller, _, map) = try makeStudio()
        controller.setViewMode(.tree)
        controller.canvas.selectNode(try id("showHome", in: map))
        XCTAssertEqual(controller.flowTree.model.rootID, try id("showHome", in: map))

        let load = try XCTUnwrap(controller.flowTree.model.rows.first { $0.title == "load" })
        controller.flowTree.treeView.selectRow(load.id)
        XCTAssertEqual(controller.canvas.selectedNodeID, try id("load", in: map), "The row's function is selected")
        XCTAssertEqual(controller.flowTree.model.rootID, try id("showHome", in: map), "and the tree keeps its root")
        XCTAssertEqual(controller.flowTree.treeView.selectedRowID, load.id)
        XCTAssertTrue(controller.isDetailCardVisible)
        XCTAssertTrue(controller.detailCard.text.contains("load"), controller.detailCard.text)

        // Hiding a node type rebuilds the graphs from the same map: the tree keeps its root and selection.
        controller.setNodeType("struct", hidden: true)
        XCTAssertEqual(controller.flowTree.model.rootID, try id("showHome", in: map))
        XCTAssertEqual(controller.flowTree.treeView.selectedRowID, load.id)
    }

    func testClickingTheChevronOpensACallAndTheKeyboardWalksTheRows() throws {
        let (controller, window, map) = try makeStudio()
        controller.setViewMode(.tree)
        let tree = controller.flowTree.treeView
        let start = try XCTUnwrap(controller.flowTree.model.rows.first { $0.title == "start" })
        XCTAssertFalse(start.isExpanded)
        let chevron = try XCTUnwrap(tree.disclosureRect(for: start.id))
        XCTAssertEqual(tree.rowID(at: NSPoint(x: chevron.midX, y: chevron.midY)), start.id)
        XCTAssertTrue(tree.isDisclosure(at: NSPoint(x: chevron.midX, y: chevron.midY)))
        tree.toggleRow(start.id)
        XCTAssertTrue(controller.flowTree.model.rows.contains { $0.title == "prepare" })

        // Down moves the selection; Left closes an open row, Right opens it again.
        tree.selectRow(start.id)
        window.makeFirstResponder(tree)
        tree.keyDown(with: try key(125, in: window))
        XCTAssertEqual(controller.flowTree.model.rows.first { $0.id == tree.selectedRowID }?.title, "prepare")
        tree.keyDown(with: try key(126, in: window))
        XCTAssertEqual(tree.selectedRowID, start.id)
        tree.keyDown(with: try key(123, in: window))
        XCTAssertFalse(controller.flowTree.model.rows.contains { $0.title == "prepare" })
        tree.keyDown(with: try key(124, in: window))
        XCTAssertTrue(controller.flowTree.model.rows.contains { $0.title == "prepare" })
        XCTAssertEqual(controller.canvas.selectedNodeID, try id("start", in: map))

        // The document is as tall as the rows, so long trees scroll.
        XCTAssertEqual(tree.frame.height, max(CGFloat(controller.flowTree.model.rows.count) * FlowTreeDocumentView.rowHeight + 24,
                                              tree.enclosingScrollView?.contentSize.height ?? 0), accuracy: 0.5)
    }

    private func key(_ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: code))
    }
}
