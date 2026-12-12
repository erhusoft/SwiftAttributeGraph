import AppKit
import XCTest
@testable import GraphViewStudio

/// The faster paths behind selecting, searching and hiding node types must give exactly what the plain ones gave.
@MainActor
final class InteractionEquivalenceTests: XCTestCase {
    private let texts = ["", "a", "A", "abc", "ABC", "aAbBcC", "f12_call", "F12_CALL", "Sources/App/Feature/File.swift", "aaab",
                         "f1_2 f12_3", "Straße", "STRASSE", "strasse", "İstanbul", "istanbul", "café", "cafe\u{301}", "CAFÉ",
                         "ﬀ", "ff", "FF", "tab\there", "nul\u{0}nul", "mix_Ä_x", "Function", "Root", "--", "{}[]()"]
    private let queries = ["a", "A", "ab", "aab", "AAB", "f12_", "F12", "file.swift", "ß", "ss", "SS", "i", "I", "İ", "é",
                           "e\u{301}", "cafe", "café", "ff", "ﬀ", "\t", "\u{0}", "_", "ä", "Ä", "function", "ROOT", "-", "}["]

    func testFastSearchMatchesLocalizedCaseInsensitiveContains() {
        for query in queries {
            let prepared = ExplorerSearchQuery(query)
            for text in texts {
                XCTAssertEqual(prepared.matches(text), text.localizedCaseInsensitiveContains(query), "\(text) / \(query)")
            }
        }
    }

    func testFastModuleNameMatchesSplittingThePath() {
        let paths = ["", "/", "//", "a", "a/b", "a/b/c", "a/b/c/d", "/a/b/c/d", "a//b/c/d", "Sources/App/Feature/File.swift",
                     "Sources/App/File.swift", "Sources/App/Feature/Sub/File.swift", "///x///y///z///w", "a/b/c/", "a/b/c/d/",
                     "Sources/Ápp/Fëature/File.swift", "x/y/zz/w/v"]
        for path in paths {
            let components = path.split(separator: "/")
            let expected = components.count > 3 ? String(components[2]) : "Root"
            XCTAssertEqual(ProjectMap.moduleName(forPath: path), expected, path)
        }
    }

    func testStatisticsCountLikeTheFilters() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Samples/stress-10k.json")
        var map = try JSONDecoder().decode(ProjectMap.self, from: Data(contentsOf: url))
        // A few labels and unresolved names, so every count has something to count.
        for index in stride(from: 0, to: map.edges.count, by: 7) { map.edges[index].label = index % 2 == 0 ? "maybe" : GraphBuiltins.callLabel }
        for index in stride(from: 0, to: map.nodes.count, by: 11) { map.nodes[index].unresolvedCalls = ["a", "b"] }
        let statistics = ProjectGraphDisplay(map: map).statistics
        var counts: [String: Int] = [:]
        for node in map.nodes { counts[map.nodeType(of: node), default: 0] += 1 }
        let callLinks = map.edges.filter { map.linkType(of: $0) == GraphBuiltins.calls.id }
        let ambiguous = callLinks.filter { ($0.label ?? GraphBuiltins.callLabel) == GraphBuiltins.callLabel }
        XCTAssertGreaterThan(callLinks.count, ambiguous.count)
        XCTAssertEqual(statistics, MapStatistics(project: map.project, counts: counts, callLinks: callLinks.count,
                                                 ambiguousCallLinks: ambiguous.count,
                                                 unresolvedCalls: map.nodes.reduce(0) { $0 + $1.unresolvedCalls.count },
                                                 callResolution: map.callResolution))
    }

    private func studio() throws -> GraphStudioViewController {
        let document = StudioMapDocument.newMap()
        var ids: [String] = []
        for index in 0..<30 {
            ids.append(try document.addNode(title: "Node\(index)", module: ["Alpha", "Beta", "Gamma"][index % 3], documentation: "Doc \(index)"))
        }
        for index in 1..<ids.count {
            try document.connect(from: ids[index - 1], to: ids[index], label: "calls")
            if index % 4 == 0 { try document.connect(from: ids[index], to: ids[0], label: "calls") }
        }
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "InteractionEquivalenceTests")!
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        controller.forceGraph.animates = false
        controller.memoryGraph.animates = false
        try controller.loadProjectMap(document.map)
        window.contentView?.layoutSubtreeIfNeeded()
        return controller
    }

    /// Every label and button title below `view`, in order.
    private func texts(in view: NSView) -> [String] {
        var result: [String] = []
        var stack: [NSView] = [view]
        while let next = stack.popLast() {
            if let field = next as? NSTextField { result.append(field.stringValue) }
            if let button = next as? NSButton { result.append(button.title) }
            stack.append(contentsOf: next.subviews.reversed())
        }
        return result
    }

    func testRevealingANodeShowsWhatSelectingItShows() throws {
        let controller = try studio()
        for node in controller.canvas.nodes.prefix(6) {
            controller.revealNode(node.id)
            let revealed = (controller.inspectedNodeID, controller.inspectorText, texts(in: controller.detailCard),
                            controller.detailCard.isHidden)
            XCTAssertEqual(revealed.0, node.id)
            // Selecting the same node again rebuilds the inspector and the card from scratch.
            controller.canvas.selectNode(node.id)
            XCTAssertEqual(controller.inspectedNodeID, revealed.0)
            XCTAssertEqual(controller.inspectorText, revealed.1)
            XCTAssertEqual(texts(in: controller.detailCard), revealed.2)
            XCTAssertEqual(controller.detailCard.isHidden, revealed.3)
        }
    }

    func testInspectorListsTheSameRelations() throws {
        let controller = try studio()
        let nodes = controller.canvas.nodes, edges = controller.canvas.edges
        let display = try XCTUnwrap(controller.projectDisplay)
        for node in nodes {
            controller.canvas.selectNode(node.id)
            let inspector = controller.graphState.inspector
            let id: String? = node.id
            // The plain filters the inspector rule used before.
            let callerIDs = Set(edges.filter { $0.to == id }.map(\.from))
            let calleeIDs = Set(edges.filter { $0.from == id }.map(\.to))
            let functions = display.map.edges.filter { $0.from == id && display.map.linkType(of: $0) == GraphBuiltins.contains.id }
                .compactMap { display.nodesByID[$0.to] }
            let calls = display.map.edges.filter { display.map.linkType(of: $0) == GraphBuiltins.calls.id }
            XCTAssertEqual(inspector.node, nodes.first { $0.id == id })
            XCTAssertEqual(inspector.callers, nodes.filter { callerIDs.contains($0.id) })
            XCTAssertEqual(inspector.callees, nodes.filter { calleeIDs.contains($0.id) })
            XCTAssertEqual(inspector.projectNode, display.nodesByID[node.id])
            XCTAssertEqual(inspector.functions, functions)
            XCTAssertEqual(inspector.projectCallers, calls.filter { $0.to == id }.compactMap { display.nodesByID[$0.from] })
            XCTAssertEqual(inspector.projectCallees, calls.filter { $0.from == id }.compactMap { display.nodesByID[$0.to] })
        }
    }

    func testHidingAndShowingATypeRebuildsTheSameGraph() throws {
        let controller = try studio()
        let display = try XCTUnwrap(controller.projectDisplay)
        let type = display.map.nodeType(of: display.map.nodes[0])
        let before = (controller.canvas.nodes.map(\.id), controller.canvas.edges, controller.forceGraph.topology.ids,
                      controller.graphState.cardPorts)
        XCTAssertEqual(before.3, CardPortLayout(map: display.map, edges: controller.canvas.edges))
        controller.setNodeType(type, hidden: true)
        XCTAssertEqual(controller.graphState.cardPorts, CardPortLayout(map: display.map, edges: controller.canvas.edges))
        controller.setNodeType(type, hidden: false)
        XCTAssertEqual(controller.canvas.nodes.map(\.id), before.0)
        XCTAssertEqual(controller.canvas.edges, before.1)
        XCTAssertEqual(controller.forceGraph.topology.ids, before.2)
        XCTAssertEqual(controller.graphState.cardPorts, before.3)
    }
}
