import AppKit
import XCTest
@testable import GraphViewStudio

/// Pins how many rules re-evaluate for each user event, so extra recomputation shows up as a failing test.
@MainActor
final class RecomputationTests: XCTestCase {
    private func studio() throws -> (GraphStudioViewController, [CallMapNode]) {
        let document = StudioMapDocument.newMap()
        var ids: [String] = []
        for index in 0..<40 {
            ids.append(try document.addNode(title: "Node\(index)", module: ["Alpha", "Beta", "Gamma", "Delta"][index % 4],
                                            documentation: ""))
        }
        for index in 1..<ids.count {
            try document.connect(from: ids[index - 1], to: ids[index], label: "calls")
            if index % 5 == 0 { try document.connect(from: ids[0], to: ids[index], label: "calls") }
        }
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "RecomputationTests")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        try controller.loadProjectMap(document.map)
        window.contentView?.layoutSubtreeIfNeeded()
        drawFrame(controller)
        return (controller, controller.canvas.nodes.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
    }

    /// Renders the force graph once, so the rules the renderer reads are pulled like in a real frame.
    private func drawFrame(_ controller: GraphStudioViewController) {
        let view = controller.forceGraph
        guard view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
    }

    private func evaluations(_ controller: GraphStudioViewController, _ event: () -> Void) -> [String: Int] {
        controller.forceGraph.model.ruleCounter.reset()
        controller.graphState.ruleCounter.reset()
        event()
        drawFrame(controller)
        return controller.ruleEvaluations.filter { $0.value > 0 }
    }

    func testTypingInSearchOnlyRunsTheSearchRule() throws {
        let (controller, _) = try studio()
        for query in ["N", "No", "Nod", "Node1"] {
            XCTAssertEqual(evaluations(controller) { controller.search(query) }, ["Explorer.Search": 1], query)
        }
        XCTAssertEqual(evaluations(controller) { controller.search("Node1") }, [:], "An unchanged query is free")
    }

    func testFocusChangeRunsInspectorAndFocusOnly() throws {
        let (controller, nodes) = try studio()
        _ = evaluations(controller) { controller.forceGraph.onNodeSelected?(nodes[3].id) }
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.onNodeSelected?(nodes[7].id) },
                       ["Explorer.Inspector": 1, "ForceGraph.Focus": 1],
                       "The global view must not walk the local scope for the hidden canvas")
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.model.hoveredID = nodes[9].id }, ["ForceGraph.Focus": 1])
        XCTAssertEqual(evaluations(controller) {}, [:], "An idle frame re-evaluates nothing")
    }

    func testFocusChangeInLocalViewRebuildsOnlyTheScopedTopology() throws {
        let (controller, nodes) = try studio()
        controller.forceGraph.onNodeSelected?(nodes[3].id)
        controller.setViewMode(.local)
        drawFrame(controller)
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.onNodeSelected?(nodes[20].id) },
                       ["Explorer.Inspector": 1, "Explorer.LocalScope": 1, "ForceGraph.Topology": 1,
                        "ForceGraph.Radii": 1, "ForceGraph.Focus": 1])
    }

    func testHiddenCanvasCatchesUpWithTheLocalScopeWhenShown() throws {
        let (controller, nodes) = try studio()
        // Selecting on the canvas turns on its local scope, even while the force graph is showing.
        controller.canvas.selectNode(nodes[20].id)
        XCTAssertNotNil(controller.graphState.localScope)
        controller.setViewMode(.canvas)
        XCTAssertEqual(controller.canvas.visibleNodeIDs, controller.graphState.localScope)
        XCTAssertTrue(controller.canvas.visibleNodeIDs?.contains(nodes[20].id) == true)
        XCTAssertEqual(evaluations(controller) { controller.canvas.selectNode(nodes[21].id) }["Explorer.LocalScope"], 1,
                       "With the canvas showing, selection updates its scope right away")
    }

    func testFilterChangeRebuildsTopologyAndCutsOffEqualResults() throws {
        let (controller, nodes) = try studio()
        controller.forceGraph.onNodeSelected?(nodes[3].id)
        drawFrame(controller)
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setFilter(\.showOrphans, to: false) },
                       ["ForceGraph.Topology": 1], "No orphans here: an equal topology stops the update")
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setFilter(\.showLabels, to: false) },
                       ["ForceGraph.Topology": 1])
        // Every node here is a file: the graph empties, and an empty frame does not pull the focus set.
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setFilter(\.showFiles, to: false) },
                       ["ForceGraph.Topology": 1, "ForceGraph.Radii": 1])
    }

    func testHidingAGroupCostsTheSameFromEitherSide() throws {
        let (controller, nodes) = try studio()
        XCTAssertTrue(controller.forceGraph.model.graph === controller.graphState.graph, "One graph, one hidden-groups attribute")
        controller.forceGraph.onNodeSelected?(nodes[3].id)
        _ = controller.graphState.visibleModules
        drawFrame(controller)
        let expected = ["Explorer.Visibility": 1, "ForceGraph.Topology": 1, "ForceGraph.Radii": 1, "ForceGraph.Focus": 1]
        // From the graph options popover (or the groups panel).
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setGroup("Beta", hidden: true) }, expected)
        // From the sidebar.
        XCTAssertEqual(evaluations(controller) { controller.setModuleVisible("Gamma", visible: false) }, expected)
        XCTAssertEqual(controller.forceGraph.model.hiddenGroups, ["Beta", "Gamma"])
        // Writing the same set again is free.
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setGroup("Beta", hidden: true) }, [:])
    }

    func testSettingsChangeOnlyRecomputesRadiiForNodeSize() throws {
        let (controller, _) = try studio()
        for key in [\ForceGraphSettings.repelForce, \.centerForce, \.linkDistance, \.lineThickness] {
            XCTAssertEqual(evaluations(controller) { controller.forceGraph.setSetting(key, to: 0.8) }, ["ForceGraph.NodeScale": 1],
                           "Forces do not change node radii")
        }
        XCTAssertEqual(evaluations(controller) { controller.forceGraph.setSetting(\.nodeSize, to: 0.8) },
                       ["ForceGraph.NodeScale": 1, "ForceGraph.Radii": 1])
    }

    func testRuleHUDShowsCountsAndResets() throws {
        let (controller, _) = try studio()
        XCTAssertFalse(controller.isRuleHUDVisible)
        controller.toggleRuleHUD(nil)
        XCTAssertTrue(controller.isRuleHUDVisible)
        controller.search("Node2")
        controller.forceGraph.setSetting(\.repelForce, to: 0.9)
        controller.ruleHUD.refresh()
        let text = controller.ruleHUD.renderedText
        XCTAssertTrue(text.contains("Explorer.Search"), text)
        XCTAssertTrue(text.contains("ForceGraph.NodeScale"), text)
        XCTAssertTrue(text.contains("draw"), text)
        XCTAssertTrue(text.contains("shared AG"), text)

        controller.ruleHUD.onReset?()
        controller.ruleHUD.refresh()
        XCTAssertTrue(controller.ruleHUD.renderedText.contains("no evaluations since reset"))
        XCTAssertTrue(controller.ruleEvaluations.isEmpty)
        controller.toggleRuleHUD(nil)
        XCTAssertFalse(controller.isRuleHUDVisible)
    }
}
