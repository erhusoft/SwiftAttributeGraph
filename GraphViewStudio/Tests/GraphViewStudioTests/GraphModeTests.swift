import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class GraphModeTests: XCTestCase {
    private func node(_ id: String, module: String = "Core", kind: String = "File", path: String? = nil) -> CallMapNode {
        CallMapNode(id: id, title: id, subtitle: kind, layer: .publicAPI, moduleName: module, filePath: path ?? "Sources/\(id).swift",
                    perfBadge: "", summary: "", position: .zero, defaultPosition: .zero)
    }

    // MARK: Geometry

    func testConvexHullDropsInteriorPoints() {
        let hull = ForceGraphGeometry.convexHull([
            CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10),
            CGPoint(x: 5, y: 5), CGPoint(x: 3, y: 7),
        ])
        XCTAssertEqual(Set(hull.map { "\($0.x),\($0.y)" }), ["0.0,0.0", "10.0,0.0", "10.0,10.0", "0.0,10.0"])
        XCTAssertFalse(ForceGraphGeometry.blobPath(around: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 5, y: 9)],
                                                  padding: 8).isEmpty)
    }

    /// A group laid out on a ring puts thousands of nodes on its hull; the blob keeps a few hundred curves (stroking
    /// one curve per hull node cost tens of milliseconds a frame) and still encloses every node.
    func testBlobAroundThousandsOfHullPointsStaysSmallAndEnclosesThem() {
        let points = (0..<4_000).map { index -> CGPoint in
            let angle = Double(index) / 4_000 * 2 * .pi
            return CGPoint(x: 300 + cos(angle) * 250, y: 300 + sin(angle) * 250)
        }
        XCTAssertGreaterThan(ForceGraphGeometry.convexHull(points).count, 1_000)
        let blob = ForceGraphGeometry.blobPath(around: points, padding: 14)
        var curves = 0
        blob.applyWithBlock { element in if element.pointee.type == .addCurveToPoint { curves += 1 } }
        XCTAssertLessThan(curves, 600)
        for point in points { XCTAssertTrue(blob.contains(point), "\(point) is outside the blob") }
    }

    /// The nodes a blob outlines: the stragglers past 1.8 times the median distance from the centroid (and past 40 pt)
    /// are left out, exactly as the per-frame closures did.
    func testBlobCoreLeavesOutStragglers() {
        var state: UInt64 = 9
        func random() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 11) / CGFloat(1 << 53)
        }
        for count in [3, 4, 57, 1_000] {
            let points = (0..<count).map { index in
                index % 17 == 5 ? CGPoint(x: 900 * random(), y: -700 * random()) : CGPoint(x: 100 + 80 * random(), y: 50 + 60 * random())
            }
            let cx = points.map(\.x).reduce(0, +) / CGFloat(points.count)
            let cy = points.map(\.y).reduce(0, +) / CGFloat(points.count)
            let distances = points.map { hypot($0.x - cx, $0.y - cy) }.sorted()
            let limit = max(40, distances[distances.count / 2] * 1.8)
            let expected = points.filter { hypot($0.x - cx, $0.y - cy) <= limit }
            XCTAssertEqual(ForceGraphGeometry.blobCore(points), expected, "\(count) points")
        }
    }

    /// The filled outline of a blob is its curved path flattened: every vertex lies on the path's curves, within a
    /// fraction of a point, and it encloses every node the path encloses.
    func testFlattenedBlobFollowsItsPath() {
        let points = (0..<600).map { index -> CGPoint in
            let angle = Double(index) / 600 * 2 * .pi
            return CGPoint(x: 300 + cos(angle) * (200 + 30 * sin(angle * 5)), y: 300 + sin(angle) * 140)
        }
        let path = ForceGraphGeometry.blobPath(around: points, padding: 20)
        let polygon = ForceGraphGeometry.flattened(path, tolerance: 0.25)
        XCTAssertGreaterThan(polygon.count, 20)
        let outline = CGMutablePath()
        outline.addLines(between: polygon)
        outline.closeSubpath()
        for point in points { XCTAssertTrue(outline.contains(point), "\(point) is outside the flattened blob") }
        // Every vertex is on the path: a thin stroke around the path contains it.
        let band = path.copy(strokingWithWidth: 0.6, lineCap: .round, lineJoin: .round, miterLimit: 4)
        for vertex in polygon { XCTAssertTrue(band.contains(vertex), "\(vertex) is off the path") }
        // A rounded rectangle (the blob of collinear nodes) flattens too.
        let line = ForceGraphGeometry.blobPath(around: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0)], padding: 10)
        XCTAssertGreaterThan(ForceGraphGeometry.flattened(line, tolerance: 0.25).count, 8)
    }

    // MARK: Query filter

    func testQueryFilterSupportsFieldsAndPlainTerms() {
        let model = ForceGraphModel()
        model.setGraph(nodes: [node("alpha"), node("beta", module: "Graph"), node("gamma", module: "Graph", kind: "Function")],
                       edges: [])
        var filters = model.filters
        filters.query = "module:graph"
        model.filters = filters
        XCTAssertEqual(Set(model.topology.ids), ["beta", "gamma"])
        filters.query = "module:graph kind:function"
        model.filters = filters
        XCTAssertEqual(model.topology.ids, ["gamma"])
        filters.query = "alp"
        model.filters = filters
        XCTAssertEqual(model.topology.ids, ["alpha"])
        filters.query = "path:sources/beta"
        model.filters = filters
        XCTAssertEqual(model.topology.ids, ["beta"])
    }

    // MARK: Group separation

    func testSeparatedGroupsPullClustersApart() {
        func spread(separate: Bool) -> Double {
            let model = ForceGraphModel()
            var nodes: [CallMapNode] = []
            var edges: [CallMapEdge] = []
            for index in 0..<80 {
                nodes.append(node("n\(index)", module: index.isMultiple(of: 2) ? "Even" : "Odd"))
                if index > 1 { edges.append(CallMapEdge(from: "n\(index)", to: "n\(index - 1)", label: "")) }
            }
            model.setGraph(nodes: nodes, edges: edges)
            var settings = model.settings
            settings.separateGroups = separate
            model.settings = settings
            let simulation = ForceSimulation()
            simulation.reset(topology: model.topology, previous: [:])
            for _ in 0..<400 { simulation.tick(topology: model.topology, settings: model.settings) }
            var sums = [CGPoint](repeating: .zero, count: 2)
            for (index, group) in model.topology.groupIndex.enumerated() {
                sums[group].x += simulation.position(index).x / 40
                sums[group].y += simulation.position(index).y / 40
            }
            return hypot(sums[0].x - sums[1].x, sums[0].y - sums[1].y)
        }
        XCTAssertGreaterThan(spread(separate: true), spread(separate: false) * 2)
    }

    // MARK: 3D

    func testDepthsAreFiniteSpreadAndProjectionRotates() {
        let topology = ForceGraphTopology(ids: ["a", "b", "c", "d"], titles: ["a", "b", "c", "d"], groupIndex: [0, 1, 2, 3],
                                          colorOverrides: [nil, nil, nil, nil], isFunction: [false, false, false, false],
                                          links: [ForceGraphLink(source: 0, target: 1)], degree: [1, 1, 0, 0],
                                          indexByID: ["a": 0, "b": 1, "c": 2, "d": 3])
        let depths = ForceGraph3D.depths(topology: topology, extent: 100, spread: 0.6)
        XCTAssertEqual(depths.count, 4)
        XCTAssertTrue(depths.allSatisfy(\.isFinite))
        XCTAssertGreaterThan((depths.max() ?? 0) - (depths.min() ?? 0), 10)

        var camera = ForceGraphCamera()
        camera.yaw = 0
        camera.pitch = 0
        let origin = camera.project(x: 0, y: 0, z: 0, extent: 100)
        XCTAssertEqual(origin.x, 0, accuracy: 1e-9)
        XCTAssertEqual(origin.y, 0, accuracy: 1e-9)
        camera.yaw = .pi / 2
        let rotated = camera.project(x: 50, y: 0, z: 0, extent: 100)
        XCTAssertEqual(rotated.x, 0, accuracy: 1e-6, "A quarter turn moves +x onto the depth axis")
        XCTAssertNotEqual(rotated.scale, 1, accuracy: 1e-6)
    }

    // MARK: Timeline

    func testTimelineVisibilityNewnessAndBuckets() {
        let timeline = ForceGraphTimeline(keys: ["a": 10, "b": 20, "c": 30, "d": 40], isDate: false)
        XCTAssertEqual(timeline.range, 10...40)
        XCTAssertEqual(timeline.visibleIDs(at: 25), ["a", "b"])
        XCTAssertEqual(timeline.newIDs(at: 30, window: 5), ["c"])
        let buckets = timeline.buckets()
        XCTAssertEqual(buckets.map(\.added).reduce(0, +), 4)
        XCTAssertEqual(buckets.map(\.end), buckets.map(\.end).sorted())
    }

    func testTimelineSplitsASingleDayIntoTimeSteps() {
        let start = 1_800_000_000.0
        var keys: [String: Double] = [:]
        for index in 0..<40 { keys["n\(index)"] = start + Double(index) * 90 }
        let timeline = ForceGraphTimeline(keys: keys, isDate: true)
        let buckets = timeline.buckets()
        XCTAssertGreaterThan(buckets.count, 4)
        XCTAssertEqual(buckets.map(\.added).reduce(0, +), 40)
        XCTAssertEqual(buckets.last?.end ?? 0, timeline.range.upperBound, accuracy: 1e-6)
        XCTAssertTrue(buckets.allSatisfy { $0.label.contains(":") }, "\(buckets.map(\.label))")
    }

    func testMapTimelineFindsSourceFilesBelowTheMapFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Package/Sources/A.swift")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "func a() {}".write(to: file, atomically: true, encoding: .utf8)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let map = try ProjectMapGenerator.generate(sources: ["Sources/A.swift": "func a() {}"], project: "Example")
        let result = MapTimeline.keys(for: map, mapURL: root.appendingPathComponent("Example.json"))
        XCTAssertTrue(result.isDate)
        XCTAssertEqual(result.keys.count, map.nodes.count)
        for value in result.keys.values { XCTAssertEqual(value, date.timeIntervalSince1970, accuracy: 1) }

        let missing = MapTimeline.keys(for: map, mapURL: nil)
        XCTAssertFalse(missing.isDate)
        XCTAssertEqual(missing.keys.count, map.nodes.count)
    }

    // MARK: Memory graph

    private func chain() -> ([CallMapNode], [CallMapEdge]) {
        let nodes = ["a", "b", "c", "d", "e"].map { node($0) }
        let edges = [
            CallMapEdge(from: "a", to: "b", label: "calls"),
            CallMapEdge(from: "d", to: "b", label: ""),
            CallMapEdge(from: "b", to: "c", label: "push"),
            CallMapEdge(from: "c", to: "e", label: ""),
        ]
        return (nodes, edges)
    }

    func testMemoryGraphLayoutPlacesCallersAndCalleesInColumns() {
        let model = MemoryGraphModel()
        let (nodes, edges) = chain()
        model.setGraph(nodes: nodes, edges: edges)
        model.focusID = "b"
        model.depth = 1
        var layout = model.layout
        XCTAssertEqual(layout.focus, "b")
        XCTAssertEqual(Set(layout.column(-1)?.ids ?? []), ["a", "d"])
        XCTAssertEqual(layout.column(0)?.ids, ["b"])
        XCTAssertEqual(layout.column(1)?.ids, ["c"])
        XCTAssertNil(layout.column(2))
        XCTAssertEqual(layout.roles["a"], .incoming)
        XCTAssertEqual(layout.roles["c"], .outgoing)
        model.depth = 2
        layout = model.layout
        XCTAssertEqual(layout.column(2)?.ids, ["e"])
        XCTAssertTrue(layout.links.contains { $0.from == "b" && $0.to == "c" && $0.label == "push" })
    }

    func testMemoryGraphHandlesCyclesAndOverflow() {
        let model = MemoryGraphModel()
        var nodes = [node("hub"), node("loop")]
        var edges = [CallMapEdge(from: "hub", to: "loop", label: ""), CallMapEdge(from: "loop", to: "hub", label: "")]
        for index in 0..<30 {
            nodes.append(node("caller\(index)"))
            edges.append(CallMapEdge(from: "caller\(index)", to: "hub", label: ""))
        }
        model.setGraph(nodes: nodes, edges: edges)
        model.columnLimit = 10
        model.focusID = "hub"
        let layout = model.layout
        XCTAssertEqual(layout.roles["loop"], .both)
        let placed = layout.columns.flatMap(\.ids)
        XCTAssertEqual(placed.count, Set(placed).count, "Every node appears once")
        XCTAssertEqual(layout.column(-1)?.ids.count, 10)
        XCTAssertEqual(layout.column(-1)?.overflow, 21)
    }

    func testMemoryGraphViewSelectsByClicking() throws {
        let view = MemoryGraphView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        view.animates = false
        let (nodes, edges) = chain()
        view.setGraph(nodes: nodes, edges: edges)
        view.focus("b")
        view.fitAll()
        var selected: String?
        view.onNodeSelected = { selected = $0 }
        let point = try XCTUnwrap(view.viewPoint(forNode: "a"))
        XCTAssertEqual(view.nodeID(at: point), "a")
        view.click(at: point)
        XCTAssertEqual(selected, "a")
        XCTAssertEqual(view.model.focusID, "a")
    }

    // MARK: Controller

    private func sampleMap() throws -> ProjectMap {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "Entry", module: "Alpha", documentation: "First node")
        let second = try document.addNode(title: "Update", module: "Beta", documentation: "Second node")
        let third = try document.addNode(title: "Step", module: "Beta", documentation: "Third node")
        try document.connect(from: first, to: second, label: "calls")
        try document.connect(from: second, to: third, label: "calls")
        return document.map
    }

    func testClickingEmptySpaceKeepsTheLocalSelection() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        let update = try XCTUnwrap(map.nodes.first { $0.name == "Update" })
        controller.forceGraph.onNodeSelected?(update.id)
        controller.setViewMode(.local)
        window.contentView?.layoutSubtreeIfNeeded()
        let graph = controller.forceGraph
        let corners = [NSPoint(x: 4, y: 4), NSPoint(x: graph.bounds.maxX - 4, y: 4),
                       NSPoint(x: 4, y: graph.bounds.maxY - 4), NSPoint(x: graph.bounds.maxX - 4, y: graph.bounds.maxY - 4)]
        let empty = try XCTUnwrap(corners.first { graph.nodeID(at: $0) == nil })
        controller.forceGraph.selectNode(at: empty)
        XCTAssertEqual(controller.canvas.selectedNodeID, update.id, "Local keeps its center on a click in empty space")
        XCTAssertEqual(controller.forceGraph.model.selectedID, update.id)
        XCTAssertNotNil(controller.forceGraph.model.scope)

        controller.setViewMode(.global)
        controller.forceGraph.selectNode(at: empty)
        XCTAssertNil(controller.canvas.selectedNodeID, "Global still clears the selection")
    }

    func testMemoryDepthUsesASliderLikeLocal() throws {
        let view = MemoryGraphView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.animates = false
        let slider = view.depthSlider
        XCTAssertEqual(slider.minValue, 1)
        XCTAssertEqual(slider.maxValue, 5, "1 to 4, then All")
        XCTAssertEqual(slider.numberOfTickMarks, 5)
        XCTAssertTrue(slider.allowsTickMarkValuesOnly)
        slider.integerValue = 3
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(slider.action), to: slider.target, from: slider))
        XCTAssertEqual(view.model.depth, 3)
        XCTAssertEqual(view.depthLabelText, "Depth 3")
        slider.integerValue = 5
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(slider.action), to: slider.target, from: slider))
        XCTAssertEqual(view.model.depth, MemoryGraphModel.allDepth)
        XCTAssertEqual(view.depthLabelText, "Depth All")
    }

    func testMemoryGraphAllDepthShowsTheWholeChainWithoutOverflow() {
        let model = MemoryGraphModel()
        // A chain of 9 behind the focus and 9 after it, plus 30 direct callers.
        var nodes = [node("focus")]
        var edges: [CallMapEdge] = []
        for index in 1...9 {
            nodes += [node("up\(index)"), node("down\(index)")]
            edges.append(CallMapEdge(from: "up\(index)", to: index == 1 ? "focus" : "up\(index - 1)", label: ""))
            edges.append(CallMapEdge(from: index == 1 ? "focus" : "down\(index - 1)", to: "down\(index)", label: ""))
        }
        for index in 0..<30 {
            nodes.append(node("caller\(index)"))
            edges.append(CallMapEdge(from: "caller\(index)", to: "focus", label: ""))
        }
        nodes.append(node("unrelated"))
        model.setGraph(nodes: nodes, edges: edges)
        model.columnLimit = 10
        model.focusID = "focus"
        model.depth = 4
        XCTAssertNil(model.layout.column(-5))
        XCTAssertEqual(model.layout.column(-1)?.overflow, 21)

        model.depth = MemoryGraphModel.allDepth
        let layout = model.layout
        XCTAssertEqual(layout.column(-9)?.ids, ["up9"])
        XCTAssertEqual(layout.column(9)?.ids, ["down9"])
        XCTAssertEqual(layout.column(-1)?.ids.count, 31, "All lifts the column limit")
        XCTAssertEqual(layout.columns.map(\.overflow).reduce(0, +), 0)
        XCTAssertNil(layout.roles["unrelated"], "All still shows only what connects to the focus")
    }

    func testModeTabsSwitchViewsAndScope() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        var pending: [NSView] = [controller.modeToolbar]
        var tabs: [String: StudioTitlebarButton] = [:]
        while let view = pending.popLast() {
            if let button = view as? StudioTitlebarButton { tabs[button.title] = button }
            pending.append(contentsOf: view.subviews)
        }
        for title in ["Global", "Local", "Groups", "3D", "History", "Memory", "Paths"] {
            XCTAssertNotNil(tabs[title], title)
        }
        for title in ["Canvas", "Symbols", "Cards"] {
            XCTAssertNil(tabs[title], "\(title) is hidden from the toolbar")
        }
        XCTAssertTrue(try XCTUnwrap(tabs["Global"]).isSelected)

        let update = try XCTUnwrap(map.nodes.first { $0.name == "Update" })
        controller.forceGraph.onNodeSelected?(update.id)
        try XCTUnwrap(tabs["Local"]).performClick(nil)
        XCTAssertEqual(controller.forceGraph.mode, .local)
        XCTAssertTrue(controller.graphState.isLocal)
        XCTAssertEqual(controller.forceGraph.model.scope, controller.graphState.localScope)

        try XCTUnwrap(tabs["Groups"]).performClick(nil)
        XCTAssertEqual(controller.forceGraph.mode, .groups)
        XCTAssertNil(controller.forceGraph.model.scope)
        XCTAssertTrue(controller.forceGraph.model.settings.separateGroups)

        try XCTUnwrap(tabs["3D"]).performClick(nil)
        XCTAssertEqual(controller.forceGraph.mode, .threeD)
        XCTAssertFalse(controller.forceGraph.model.settings.separateGroups)

        try XCTUnwrap(tabs["History"]).performClick(nil)
        XCTAssertEqual(controller.forceGraph.mode, .history)
        XCTAssertNotNil(controller.forceGraph.timeline)

        try XCTUnwrap(tabs["Memory"]).performClick(nil)
        XCTAssertTrue(controller.forceGraph.isHidden)
        XCTAssertFalse(controller.memoryGraph.isHidden)
        XCTAssertEqual(controller.memoryGraph.model.focusID, update.id)
        let entry = try XCTUnwrap(map.nodes.first { $0.name == "Entry" })
        controller.memoryGraph.onNodeSelected?(entry.id)
        XCTAssertEqual(controller.inspectedNodeID, entry.id)
        XCTAssertEqual(controller.memoryGraph.model.focusID, entry.id)

        // The canvas views are hidden from the toolbar but still work.
        controller.setViewMode(.canvas)
        XCTAssertTrue(controller.memoryGraph.isHidden)
        XCTAssertFalse(controller.canvas.isHidden)
    }

    func testModeToolbarFitsNarrowWindows() throws {
        let controller = GraphStudioViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 900, height: 600))
        window.contentView?.layoutSubtreeIfNeeded()
        controller.viewDidLayout()
        window.contentView?.layoutSubtreeIfNeeded()
        let panel = controller.splitView.subviews[1]
        var pending = [panel]
        while let view = pending.popLast() {
            if let button = view as? StudioTitlebarButton, !button.isHidden, button.superview is NSStackView {
                let frame = button.convert(button.bounds, to: panel)
                XCTAssertLessThanOrEqual(frame.maxX, panel.bounds.maxX + 0.5, button.title)
            }
            pending.append(contentsOf: view.subviews)
        }
    }
}
