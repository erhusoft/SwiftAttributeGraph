import AppKit
import XCTest
@testable import GraphViewStudio

@MainActor
final class ForceGraphTests: XCTestCase {
    private func node(_ id: String, module: String = "Core", kind: String = "File") -> CallMapNode {
        CallMapNode(id: id, title: id, subtitle: kind, layer: .publicAPI, moduleName: module, filePath: "\(id).swift",
                    perfBadge: "", summary: "", position: .zero, defaultPosition: .zero)
    }

    private func sampleGraph() -> ([CallMapNode], [CallMapEdge]) {
        let nodes = [
            node("a"), node("b"), node("c", module: "Graph"),
            node("f1", kind: "Function"), node("f2", module: "Graph", kind: "Function"),
            node("orphan", module: "Graph"),
        ]
        let edges = [
            CallMapEdge(from: "a", to: "b", label: ""),
            CallMapEdge(from: "b", to: "c", label: ""),
            CallMapEdge(from: "a", to: "f1", label: "contains"),
            CallMapEdge(from: "c", to: "f2", label: "contains"),
            CallMapEdge(from: "f1", to: "f2", label: "possible call"),
            CallMapEdge(from: "a", to: "missing", label: ""),
        ]
        return (nodes, edges)
    }

    func testTopologyKeepsValidLinksAndComputesDegree() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        let topology = model.topology
        XCTAssertEqual(topology.ids.count, 6)
        XCTAssertEqual(topology.links.count, 5, "Links to unknown nodes are dropped")
        let a = try! XCTUnwrap(topology.ids.firstIndex(of: "a"))
        XCTAssertEqual(topology.degree[a], 2)
        XCTAssertEqual(topology.degree[topology.ids.firstIndex(of: "orphan")!], 0)
    }

    func testFiltersHideFunctionsOrphansAndGroups() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        var filters = model.filters
        filters.showFunctions = false
        model.filters = filters
        XCTAssertEqual(Set(model.topology.ids), ["a", "b", "c", "orphan"])
        XCTAssertEqual(model.topology.links.count, 2)

        filters.showOrphans = false
        model.filters = filters
        XCTAssertEqual(Set(model.topology.ids), ["a", "b", "c"])

        filters.showFunctions = true
        model.filters = filters
        model.hiddenGroups = ["Graph"]
        XCTAssertEqual(Set(model.topology.ids), ["a", "b", "f1"])
    }

    func testScopeRestrictsVisibleNodes() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        model.scope = ["a", "b"]
        XCTAssertEqual(Set(model.topology.ids), ["a", "b"])
        model.scope = nil
        XCTAssertEqual(model.topology.ids.count, 6)
    }

    func testGroupsAreOrderedBySizeWithStableColors() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        XCTAssertEqual(model.groups.map(\.name), ["Core", "Graph"])
        XCTAssertEqual(model.groups.map(\.count), [3, 3])
        XCTAssertEqual(model.groups.map(\.colorIndex), [0, 1])
        let topology = model.topology
        XCTAssertEqual(topology.groupIndex[topology.ids.firstIndex(of: "c")!], 1)
    }

    func testFocusIncludesHoveredNodeAndNeighbors() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        XCTAssertNil(model.focus)
        model.hoveredID = "b"
        XCTAssertEqual(model.focus, ["a", "b", "c"])
        model.hoveredID = nil
        model.selectedID = "f2"
        XCTAssertEqual(model.focus, ["c", "f1", "f2"])
    }

    func testSettingsChangeDoesNotRebuildTopology() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        _ = model.topology
        let builds = model.topologyBuildCount
        var settings = model.settings
        settings.repelForce = 0.9
        model.settings = settings
        _ = model.topology
        XCTAssertEqual(model.topologyBuildCount, builds)
        model.hoveredID = "a"
        _ = model.topology
        XCTAssertEqual(model.topologyBuildCount, builds)
    }

    func testSimulationSettlesWithoutInvalidPositions() {
        let model = ForceGraphModel()
        var nodes: [CallMapNode] = []
        var edges: [CallMapEdge] = []
        for index in 0..<300 {
            nodes.append(node("n\(index)", module: "M\(index % 5)"))
            if index > 0 { edges.append(CallMapEdge(from: "n\(index)", to: "n\(index / 3)", label: "")) }
        }
        model.setGraph(nodes: nodes, edges: edges)
        let simulation = ForceSimulation()
        simulation.reset(topology: model.topology, previous: [:])
        var ticks = 0
        while simulation.isActive && ticks < 2_000 {
            simulation.tick(topology: model.topology, settings: model.settings)
            ticks += 1
        }
        XCTAssertFalse(simulation.isActive, "Simulation should cool down")
        XCTAssertTrue(simulation.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        let topology = model.topology
        var linked = 0.0
        for link in topology.links {
            linked += hypot(simulation.positions[link.source].x - simulation.positions[link.target].x,
                            simulation.positions[link.source].y - simulation.positions[link.target].y)
        }
        linked /= Double(topology.links.count)
        var random = 0.0
        for index in 0..<200 {
            let i = (index * 37) % 300, j = (index * 101 + 7) % 300
            random += hypot(simulation.positions[i].x - simulation.positions[j].x,
                            simulation.positions[i].y - simulation.positions[j].y)
        }
        random /= 200
        XCTAssertLessThan(linked, random, "Linked nodes should sit closer than arbitrary pairs")
    }

    func testSimulationKeepsPreviousPositionsAndPinnedNodes() {
        let model = ForceGraphModel()
        let (nodes, edges) = sampleGraph()
        model.setGraph(nodes: nodes, edges: edges)
        let simulation = ForceSimulation()
        simulation.reset(topology: model.topology, previous: ["a": CGPoint(x: 500, y: -200)])
        let a = model.topology.ids.firstIndex(of: "a")!
        XCTAssertEqual(simulation.positions[a], CGPoint(x: 500, y: -200))
        simulation.pin(a, at: CGPoint(x: 40, y: 40))
        for _ in 0..<50 { simulation.tick(topology: model.topology, settings: model.settings) }
        XCTAssertEqual(simulation.positions[a], CGPoint(x: 40, y: 40))
        simulation.unpin(a)
        XCTAssertTrue(simulation.isActive)
    }

    func testViewHitTestingAndSelection() throws {
        let view = ForceGraphView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.animates = false
        let (nodes, edges) = sampleGraph()
        view.setGraph(nodes: nodes, edges: edges)
        view.settle(maxTicks: 400)
        view.fitAll()
        var selected: String?
        view.onNodeSelected = { selected = $0 }
        let point = try XCTUnwrap(view.viewPoint(forNode: "c"))
        XCTAssertEqual(view.nodeID(at: point), "c")
        view.selectNode(at: point)
        XCTAssertEqual(selected, "c")
        XCTAssertEqual(view.model.selectedID, "c")
        view.selectNode(at: NSPoint(x: -500, y: -500))
        XCTAssertNil(selected)
    }

    func testViewPreservesPositionsWhenGraphIsReplaced() throws {
        let view = ForceGraphView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.animates = false
        let (nodes, edges) = sampleGraph()
        view.setGraph(nodes: nodes, edges: edges)
        view.settle(maxTicks: 300)
        let before = try XCTUnwrap(view.worldPosition(forNode: "a"))
        view.setGraph(nodes: nodes + [node("z")], edges: edges)
        XCTAssertEqual(view.worldPosition(forNode: "a"), before)
        XCTAssertNotNil(view.worldPosition(forNode: "z"))
    }
}

@MainActor
final class ForceGraphControllerTests: XCTestCase {
    private func sampleMap() throws -> ProjectMap {
        let document = StudioMapDocument.newMap()
        let first = try document.addNode(title: "Entry", module: "Alpha", documentation: "First node")
        let second = try document.addNode(title: "Update", module: "Beta", documentation: "Second node")
        let third = try document.addNode(title: "Step", module: "Beta", documentation: "Third node")
        try document.connect(from: first, to: second, label: "calls")
        try document.connect(from: second, to: third, label: "calls")
        return document.map
    }

    func testForceGraphMirrorsMapAndDrivesInspector() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        XCTAssertEqual(Set(controller.forceGraph.model.topology.ids), Set(map.nodes.map(\.id)))
        let entry = try XCTUnwrap(map.nodes.first { $0.name == "Entry" })
        controller.forceGraph.onNodeSelected?(entry.id)
        XCTAssertEqual(controller.inspectedNodeID, entry.id)
        XCTAssertEqual(controller.forceGraph.model.selectedID, entry.id)
        XCTAssertFalse(controller.graphState.isLocal, "Selecting in the global graph keeps it global")
        XCTAssertEqual(controller.forceGraph.model.topology.ids.count, map.nodes.count)

        controller.setViewMode(.local)
        XCTAssertTrue(controller.graphState.isLocal)
        XCTAssertEqual(controller.forceGraph.model.scope, controller.graphState.localScope)
        controller.setViewMode(.global)
        XCTAssertNil(controller.forceGraph.model.scope)

        controller.forceGraph.onNodeSelected?(nil)
        XCTAssertNil(controller.inspectedNodeID)
    }

    func testSidebarSelectionAndSearchReachTheForceGraph() throws {
        let controller = GraphStudioViewController()
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        let map = try sampleMap()
        try controller.loadProjectMap(map)
        let step = try XCTUnwrap(map.nodes.first { $0.name == "Step" })
        controller.focusNode(step.id)
        XCTAssertEqual(controller.forceGraph.model.selectedID, step.id)
        controller.search("upd")
        XCTAssertEqual(controller.forceGraph.model.searchMatches.count, 1)
        _ = controller.closeMap()
        XCTAssertTrue(controller.forceGraph.model.topology.ids.isEmpty)
    }
}
