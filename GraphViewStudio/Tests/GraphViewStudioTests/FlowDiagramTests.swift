import AppKit
import XCTest
@testable import GraphViewStudio

/// The Tree view drawn as a flowchart: a box per row from left to right, the trigger first, conditions as decisions,
/// branches as labels, calls as boxes that open; curved links from each row to its children.
@MainActor
final class FlowDiagramTests: XCTestCase {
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
    }
    """

    private func makeModel() throws -> (FlowTreeModel, ProjectMap) {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/App.swift": source], project: "App")
        let model = FlowTreeModel()
        model.setMap(map)
        model.rootID = try XCTUnwrap(map.nodes.first { $0.name == "launch" }).id
        return (model, map)
    }

    private func children(of rows: [FlowTreeRow]) -> [String: [String]] {
        var children: [String: [String]] = [:]
        var stack: [FlowTreeRow] = []
        for row in rows {
            while let last = stack.last, last.depth >= row.depth { stack.removeLast() }
            if let parent = stack.last { children[parent.id, default: []].append(row.id) }
            stack.append(row)
        }
        return children
    }

    func testLayoutPlacesChildrenToTheRightWithoutOverlap() throws {
        let (model, _) = try makeModel()
        model.expandAll()
        let rows = model.rows
        let layout = FlowDiagramLayout.layout(rows) { row in CGSize(width: 60 + CGFloat(row.title.count) * 7, height: 34) }
        XCTAssertEqual(Set(layout.frames.keys), Set(rows.map(\.id)))
        let frames = rows.map { layout.frames[$0.id]! }
        for (index, frame) in frames.enumerated() {
            for other in frames[(index + 1)...] { XCTAssertFalse(frame.intersects(other), "\(frame) overlaps \(other)") }
        }
        for (parent, kids) in children(of: rows) {
            let parentFrame = layout.frames[parent]!
            let first = layout.frames[kids.first!]!, last = layout.frames[kids.last!]!
            for kid in kids { XCTAssertGreaterThan(layout.frames[kid]!.minX, parentFrame.maxX, "Children are to the right") }
            // A parent sits level with the middle of its children, like a flowchart's fork.
            XCTAssertEqual(parentFrame.midY, (first.midY + last.midY) / 2, accuracy: 0.5)
        }
        // Siblings keep the order the code has, top to bottom.
        for kids in children(of: rows).values {
            let ys = kids.map { layout.frames[$0]!.midY }
            XCTAssertEqual(ys, ys.sorted())
        }
        XCTAssertTrue(NSRect(origin: .zero, size: layout.size).contains(frames.reduce(frames[0]) { $0.union($1) }))
    }

    func testLayoutOfADeepChainIsIterative() {
        let rows = (0..<3000).map { FlowTreeRow(id: "r\($0)", depth: $0, kind: $0 == 0 ? .trigger : .action, title: "f\($0)", owner: nil,
                                                 nodeID: "f\($0)", module: nil, line: nil, hasChildren: $0 < 2999, isExpanded: $0 < 2999) }
        let layout = FlowDiagramLayout.layout(rows) { _ in CGSize(width: 80, height: 30) }
        XCTAssertEqual(layout.frames.count, 3000)
        XCTAssertEqual(layout.frames["r2999"]!.midY, layout.frames["r0"]!.midY, accuracy: 0.5, "A chain is one straight line")
    }

    func testDiagramIsTheDefaultAndSharesSelectionAndOpeningWithTheList() throws {
        let (model, map) = try makeModel()
        _ = model
        let view = FlowTreeView(frame: NSRect(x: 0, y: 0, width: 1200, height: 700))
        view.setMap(map)
        view.focus(try XCTUnwrap(map.nodes.first { $0.name == "launch" }).id)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.displayMode, .diagram)
        XCTAssertFalse(view.diagramView.enclosingScrollView!.isHidden)
        XCTAssertTrue(view.treeView.enclosingScrollView!.isHidden)
        XCTAssertTrue(view.focusView === view.diagramView)

        var selected: [String] = []
        view.onNodeSelected = { selected.append($0) }
        let home = try XCTUnwrap(view.model.rows.first { $0.title == "showHome" })
        let frame = try XCTUnwrap(view.diagramView.frame(of: home.id))
        XCTAssertEqual(view.diagramView.rowID(at: NSPoint(x: frame.midX, y: frame.midY)), home.id)
        view.diagramView.click(at: NSPoint(x: frame.midX, y: frame.midY))
        XCTAssertEqual(view.treeView.selectedRowID, home.id, "Selecting in the diagram selects the row")
        XCTAssertEqual(selected, [home.nodeID!])

        // The badge on a box that opens toggles it, in both views.
        let badge = try XCTUnwrap(view.diagramView.toggleRect(of: home.id))
        XCTAssertNil(view.diagramView.toggleRect(of: try XCTUnwrap(view.model.rows.first { $0.title == "showLogin" }).id))
        view.diagramView.click(at: NSPoint(x: badge.midX, y: badge.midY))
        XCTAssertTrue(view.model.rows.contains { $0.title == "load" })
        XCTAssertNotNil(view.diagramView.frame(of: try XCTUnwrap(view.model.rows.first { $0.title == "load" }).id))

        // Switching to the list keeps what is open and selected.
        view.setDisplayMode(.list)
        XCTAssertTrue(view.diagramView.enclosingScrollView!.isHidden)
        XCTAssertFalse(view.treeView.enclosingScrollView!.isHidden)
        XCTAssertTrue(view.focusView === view.treeView)
        XCTAssertEqual(view.treeView.selectedRowID, home.id)
        XCTAssertTrue(view.model.rows.contains { $0.title == "load" })

        // The diagram grows with the tree and zooms with the scroll view.
        view.setDisplayMode(.diagram)
        let size = view.diagramView.frame.size
        view.model.expandAll()
        view.treeView.reload()
        XCTAssertGreaterThanOrEqual(view.diagramView.frame.height, size.height)
        XCTAssertTrue(try XCTUnwrap(view.diagramView.enclosingScrollView).allowsMagnification)
    }

    /// A window holding a Tree view rooted at `launch`, with every row open so the diagram is larger than the view.
    private func makeWindowedTree(width: CGFloat = 520, height: CGFloat = 260) throws -> (FlowTreeView, NSWindow) {
        let (_, map) = try makeModel()
        let view = FlowTreeView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.setMap(map)
        view.focus(try XCTUnwrap(map.nodes.first { $0.name == "launch" }).id)
        view.model.expandAll()
        view.treeView.reload()
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    private func visibleRect(_ view: FlowTreeView) -> NSRect { view.diagramView.enclosingScrollView!.contentView.bounds }

    func testDraggingTheDiagramMovesTheViewWithoutSelecting() throws {
        let (view, _) = try makeWindowedTree()
        let diagram = view.diagramView
        diagram.list?.selectedRowID = nil
        diagram.scroll(clipTo: .zero)
        let start = visibleRect(view).origin
        // A drag to the left and up shows what is to the right and below.
        let from = diagram.convert(NSPoint(x: visibleRect(view).midX, y: visibleRect(view).midY), to: nil)
        diagram.beginPointer(atWindow: from)
        diagram.movePointer(toWindow: NSPoint(x: from.x - 120, y: from.y + 40))
        diagram.endPointer(atWindow: NSPoint(x: from.x - 120, y: from.y + 40))
        let moved = visibleRect(view).origin
        XCTAssertEqual(moved.x, start.x + 120, accuracy: 0.5)
        XCTAssertEqual(moved.y, start.y + 40, accuracy: 0.5)
        XCTAssertNil(diagram.list?.selectedRowID, "A drag is not a click")

        // It stops at the edges of the diagram.
        diagram.beginPointer(atWindow: from)
        diagram.movePointer(toWindow: NSPoint(x: from.x + 5000, y: from.y - 5000))
        diagram.endPointer(atWindow: NSPoint(x: from.x + 5000, y: from.y - 5000))
        XCTAssertEqual(visibleRect(view).origin, .zero)

        // A press that hardly moves is a click on the box under it.
        let home = try XCTUnwrap(view.model.rows.first { $0.title == "showHome" })
        diagram.scrollToVisible(try XCTUnwrap(diagram.frame(of: home.id)))
        let box = try XCTUnwrap(diagram.frame(of: home.id))
        let point = diagram.convert(NSPoint(x: box.midX, y: box.midY), to: nil)
        diagram.beginPointer(atWindow: point)
        diagram.movePointer(toWindow: NSPoint(x: point.x + 1, y: point.y))
        diagram.endPointer(atWindow: NSPoint(x: point.x + 1, y: point.y))
        XCTAssertEqual(diagram.list?.selectedRowID, home.id)
    }

    func testZoomIsClampedAndFitShowsTheWholeDiagram() throws {
        let (view, _) = try makeWindowedTree()
        var reported = 0
        view.onZoomChanged = { reported += 1 }
        XCTAssertEqual(view.zoom, 1)
        view.setZoom(1.5)
        XCTAssertEqual(view.zoom, 1.5, accuracy: 0.001)
        view.setZoom(10)
        XCTAssertEqual(view.zoom, FlowTreeView.maximumZoom, accuracy: 0.001)
        view.setZoom(0.01)
        XCTAssertEqual(view.zoom, FlowTreeView.minimumZoom, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(reported, 3)

        view.fitAll()
        XCTAssertLessThan(view.zoom, 1, "This diagram is larger than the view")
        let whole = NSRect(origin: .zero, size: view.diagramView.contentSize)
        for row in view.model.rows {
            let frame = try XCTUnwrap(view.diagramView.frame(of: row.id))
            XCTAssertTrue(visibleRect(view).insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(row.title) is out of view")
            XCTAssertTrue(whole.contains(frame))
        }
        // A small diagram is not blown up past 100 %.
        let (large, _) = try makeWindowedTree(width: 1600, height: 1000)
        large.setZoom(0.5)
        large.fitAll()
        XCTAssertEqual(large.zoom, 1, accuracy: 0.001)

        // The list does not zoom.
        view.setDisplayMode(.list)
        XCTAssertEqual(view.zoom, 1)
    }

    func testChoosingATriggerShowsItsRoot() throws {
        let (view, _) = try makeWindowedTree(width: 400, height: 200)
        let root = try XCTUnwrap(view.diagramView.frame(of: "root"))
        XCTAssertTrue(visibleRect(view).intersects(root))
        view.diagramView.enclosingScrollView!.contentView.scroll(to: NSPoint(x: 600, y: 300))
        let start = try XCTUnwrap(view.model.map?.nodes.first { $0.name == "start" })
        view.focus(start.id)
        let newRoot = try XCTUnwrap(view.diagramView.frame(of: "root"))
        XCTAssertTrue(visibleRect(view).contains(NSPoint(x: newRoot.minX, y: newRoot.midY)))
    }

    func testToolbarZoomAndFitDriveTheDiagram() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "FlowDiagramTests")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = controller
        let (_, map) = try makeModel()
        try controller.loadProjectMap(map)
        controller.setViewMode(.tree)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(controller.zoomTitle, "100%")
        controller.zoomIn()
        XCTAssertEqual(controller.flowTree.zoom, 1.18, accuracy: 0.001)
        XCTAssertEqual(controller.zoomTitle, "118%")
        controller.zoomOut()
        controller.zoomOut()
        XCTAssertEqual(controller.zoomTitle, "\(Int((100 / 1.18).rounded()))%")
        controller.fit()
        XCTAssertEqual(controller.zoomTitle, "\(Int((controller.flowTree.zoom * 100).rounded()))%")
        controller.flowTree.setDisplayMode(.list)
        XCTAssertEqual(controller.zoomTitle, "100%")
    }
}
