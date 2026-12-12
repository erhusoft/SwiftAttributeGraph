import AppKit
import XCTest
@testable import GraphViewStudio

/// The neutral graph model, its sources (Swift code, JSON, Markdown notes), configurable types and the generated
/// framework catalog.
@MainActor
final class GraphSourceTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GraphSourceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private let swiftSources = [
        "Sources/Demo/Alpha.swift": """
        /// Starts everything.
        func start(count: Int) -> Int { helper(); return count }
        func helper() { missing() }
        """,
        "Sources/Demo/Beta.swift": "func finish() { helper() }",
    ]

    // MARK: Neutral model

    func testNeutralModelValidatesIdentifiersLinksAndTypes() throws {
        var document = GraphDocument(title: "Demo",
                                     nodeTypes: [GraphNodeType(id: "note", name: "Note", colorHex: "#3478F6", shape: .square)],
                                     linkTypes: [GraphLinkType(id: "link", name: "Link")],
                                     nodes: [GraphNode(id: "a", label: "A", type: "note"), GraphNode(id: "b", label: "B", type: "note")],
                                     links: [GraphLink(from: "a", to: "b", type: "link", label: "mentions")])
        XCTAssertNoThrow(try document.validate())
        XCTAssertEqual(document.nodeType("note")?.shape, .square)

        document.nodes.append(GraphNode(id: "a", label: "Again", type: "note"))
        XCTAssertThrowsError(try document.validate(), "Duplicate identifiers")
        document.nodes.removeLast()
        document.links.append(GraphLink(from: "a", to: "nowhere", type: "link"))
        XCTAssertThrowsError(try document.validate(), "Unknown endpoint")
        document.links.removeLast()
        document.nodes.append(GraphNode(id: "c", label: "C", type: "ghost"))
        XCTAssertThrowsError(try document.validate(), "Undeclared node type")
        document.nodes.removeLast()
        document.nodeTypes[0].colorHex = "blue"
        XCTAssertThrowsError(try document.validate(), "Bad color")
    }

    // MARK: Swift source

    func testSwiftAnalyzerIsOneSourceOfTheNeutralModel() throws {
        let document = try SwiftCodeGraphSource.document(sources: swiftSources, project: "Demo")
        XCTAssertEqual(Set(document.nodeTypes.map(\.id)), ["file", "function"])
        XCTAssertEqual(Set(document.linkTypes.map(\.id)), ["contains", "calls"])
        let start = try XCTUnwrap(document.nodes.first { $0.label == "start" })
        XCTAssertEqual(start.type, "function")
        XCTAssertEqual(start.source, GraphSourceLocation(path: "Sources/Demo/Alpha.swift", line: 2))
        XCTAssertEqual(start.summary, "Starts everything.")
        XCTAssertEqual(start.properties["inputs"], ["count: Int"])
        XCTAssertEqual(start.properties["output"], ["Int"])
        let helper = try XCTUnwrap(document.nodes.first { $0.label == "helper" })
        XCTAssertEqual(helper.properties["unresolvedCalls"], ["missing"])
        // `helper` has one declaration that fits, so the call is certain.
        XCTAssertTrue(document.links.contains(GraphLink(from: start.id, to: helper.id, type: "calls", label: "call")))

        // The app's map is an adapter over the neutral model, and the conversion is lossless both ways.
        let map = try ProjectMap(document: document)
        XCTAssertEqual(map, try ProjectMapGenerator.generate(sources: swiftSources, project: "Demo"))
        XCTAssertEqual(GraphDocument(map: map), document)
    }

    // MARK: JSON

    func testJSONExportImportRoundTripsAndTheReadmeExampleLoads() throws {
        var document = try SwiftCodeGraphSource.document(sources: swiftSources, project: "Demo")
        document.nodes[0].x = 12
        document.nodes[0].y = -4
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("demo.graph.json")
        try JSONGraphSource.export(document, to: url)
        XCTAssertEqual(try JSONGraphSource(url: url).load(), document)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"format\" : \"graphviewstudio.graph\""), text)

        // The README documents the format with an example; it must stay loadable.
        let readme = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("README.md")
        let markdown = try String(contentsOf: readme, encoding: .utf8)
        let start = try XCTUnwrap(markdown.range(of: "```json\n"))
        let end = try XCTUnwrap(markdown.range(of: "\n```", range: start.upperBound..<markdown.endIndex))
        let example = try GraphJSON.decode(Data(markdown[start.upperBound..<end.lowerBound].utf8))
        XCTAssertFalse(example.nodes.isEmpty)
        XCTAssertFalse(example.links.isEmpty)
        XCTAssertNoThrow(try ProjectMap(document: example))

        XCTAssertThrowsError(try GraphJSON.decode(Data(#"{"format":"something.else","version":1}"#.utf8)))
    }

    // MARK: Markdown notes

    func testMarkdownNotesBecomeNodesAndWikiLinksBecomeLinks() throws {
        let folder = try temporaryFolder()
        try write("""
        # Alpha project
        The first note links to [[Beta]], [[gamma|a lowercase alias]] and [[Beta#Details]] again.
        It also points at [[Missing note]].
        """, to: folder.appendingPathComponent("Alpha.md"))
        try write("Beta has no heading.\n\nSecond paragraph.", to: folder.appendingPathComponent("Projects/Beta.md"))
        try write("# Gamma\nBack to [[Alpha]].", to: folder.appendingPathComponent("Projects/Deep/Gamma.markdown"))
        try write("not a note", to: folder.appendingPathComponent("image.png"))

        let document = try MarkdownNotesGraphSource(folder: folder).load()
        try document.validate()
        let byLabel = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.label, $0) })
        XCTAssertEqual(Set(byLabel.keys), ["Alpha project", "Beta", "Gamma", "Missing note"])
        XCTAssertEqual(byLabel["Alpha project"]?.group, "Notes")
        XCTAssertEqual(byLabel["Beta"]?.group, "Projects")
        XCTAssertEqual(byLabel["Gamma"]?.group, "Projects/Deep")
        XCTAssertEqual(byLabel["Beta"]?.summary, "Beta has no heading.")
        XCTAssertEqual(byLabel["Alpha project"]?.source?.path, "Alpha.md")
        XCTAssertEqual(byLabel["Missing note"]?.type, "unresolved")
        XCTAssertEqual(byLabel["Alpha project"]?.type, "note")

        let alpha = try XCTUnwrap(byLabel["Alpha project"]?.id)
        let targets = document.links.filter { $0.from == alpha }.compactMap { link in document.nodes.first { $0.id == link.to }?.label }
        XCTAssertEqual(targets.sorted(), ["Beta", "Gamma", "Missing note"], "Duplicate links collapse; aliases and headings resolve")
        XCTAssertTrue(document.links.allSatisfy { $0.type == "wikilink" })
        XCTAssertTrue(document.links.contains { $0.from == byLabel["Gamma"]?.id && $0.to == alpha })
    }

    // MARK: Types

    func testNodeTypesDriveColorSymbolAndShapeAndCanBeEdited() throws {
        let document = GraphDocument(
            title: "Typed",
            nodeTypes: [GraphNodeType(id: "service", name: "Service", colorHex: "#E74C3C", shape: .hexagon, symbol: "gearshape.fill"),
                        GraphNodeType(id: "store", name: "Store")],
            linkTypes: [GraphLinkType(id: "reads", name: "Reads", colorHex: "#2ECC71", dashed: true)],
            nodes: [GraphNode(id: "api", label: "API", type: "service", group: "Backend"),
                    GraphNode(id: "db", label: "DB", type: "store", group: "Backend", colorHex: "#9B51E0")],
            links: [GraphLink(from: "api", to: "db", type: "reads", label: "reads")])
        let map = try ProjectMap(document: document)
        let display = ProjectGraphDisplay(map: map)
        let nodes = display.graph(allNodes: true).nodes
        let api = try XCTUnwrap(nodes.first { $0.id == "api" })
        XCTAssertEqual(api.colorOverride.flatMap { try? NodeAppearance.hex(from: $0) }, "#E74C3C", "Type color")
        XCTAssertEqual(api.sfSymbolName, "gearshape.fill", "Type symbol")
        XCTAssertEqual(api.subtitle, "Service")
        let db = try XCTUnwrap(nodes.first { $0.id == "db" })
        XCTAssertEqual(db.colorOverride.flatMap { try? NodeAppearance.hex(from: $0) }, "#9B51E0", "A node's own color wins")
        XCTAssertEqual(display.shape(forNode: "api"), .hexagon)
        XCTAssertEqual(display.shape(forNode: "db"), .circle)
        XCTAssertEqual(display.linkStyle(from: "api", to: "db")?.dashed, true)

        let editable = try StudioMapDocument.generated(map)
        try editable.updateNodeType("store", colorHex: "#3478F6", shape: .diamond, symbol: "cylinder.fill")
        XCTAssertEqual(editable.map.nodeTypes?.first { $0.id == "store" },
                       GraphNodeType(id: "store", name: "Store", colorHex: "#3478F6", shape: .diamond, symbol: "cylinder.fill"))
        XCTAssertThrowsError(try editable.updateNodeType("store", colorHex: "#12", shape: .circle, symbol: nil))
        XCTAssertThrowsError(try editable.updateNodeType("nope", colorHex: nil, shape: .circle, symbol: nil))
        try editable.setNodeType("db", to: "service")
        XCTAssertEqual(editable.map.nodes.first { $0.id == "db" }?.type, "service")
    }

    // MARK: App

    func testStudioOpensExportsAndImportsNeutralGraphs() throws {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "GraphSourceTests")!
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        let folder = try temporaryFolder()

        // A neutral JSON graph opens like a map, keeps its format on save, and shows its types.
        let typed = GraphDocument(
            title: "Typed",
            nodeTypes: [GraphNodeType(id: "service", name: "Service", colorHex: "#E74C3C", shape: .hexagon)],
            linkTypes: [GraphLinkType(id: "uses", name: "Uses")],
            nodes: [GraphNode(id: "api", label: "API", type: "service", group: "Backend"),
                    GraphNode(id: "web", label: "Web", type: "service", group: "Frontend")],
            links: [GraphLink(from: "web", to: "api", type: "uses", label: "calls")])
        let url = folder.appendingPathComponent("typed.graph.json")
        try JSONGraphSource.export(typed, to: url)
        try controller.openMap(at: url)
        XCTAssertEqual(Set(controller.canvas.nodes.map(\.id)), ["api", "web"])
        XCTAssertEqual(controller.forceGraph.shape(forNode: "api"), .hexagon)
        try XCTUnwrap(controller.document).save(to: url)
        XCTAssertEqual(try JSONGraphSource(url: url).load(), typed, "Saving keeps the neutral format")

        // Export of any map writes the neutral format.
        let exported = folder.appendingPathComponent("export.graph.json")
        try controller.exportGraph(to: exported)
        XCTAssertEqual(try JSONGraphSource(url: exported).load().nodes.count, 2)

        // A notes folder imports as a new, unsaved map.
        try write("# One\nSee [[Two]].", to: folder.appendingPathComponent("notes/One.md"))
        try write("# Two", to: folder.appendingPathComponent("notes/Two.md"))
        try controller.importNotes(at: folder.appendingPathComponent("notes"))
        XCTAssertEqual(Set(controller.canvas.nodes.map(\.title)), ["One", "Two"])
        XCTAssertEqual(controller.canvas.edges.count, 1)
        XCTAssertNil(controller.document?.url)
    }

    // MARK: Generated catalog

    func testFrameworkCatalogIsGeneratedFromTheSwiftSyntaxAnalysis() throws {
        let sources = [
            "Sources/Lib/Lib.swift": "/// The library namespace.\nenum Lib {}\n",
            "Sources/Lib/Graph/Graph.swift": "/// The graph.\nfinal class Graph { var nodes: [Node] = [] }\nstruct Edge {}\n",
            "Sources/Lib/Graph/Graph+Update.swift": "extension Graph {\n    func update(_ node: Node) {}\n}\n",
            "Sources/Lib/Node/Node.swift": "/// A node in a graph.\nstruct Node { let graph: Graph? = nil }\n",
        ]
        let catalog = try FrameworkCatalogGenerator.catalog(sources: sources, project: "Lib")
        XCTAssertEqual(catalog.modules, ["Root", "Graph", "Node"])
        let graph = try XCTUnwrap(catalog.files.first { $0.title == "Graph.swift" })
        XCTAssertEqual(graph.id, "file_Graph_Graph")
        XCTAssertEqual(graph.module, "Graph")
        XCTAssertEqual(graph.subtitle, "Graph, Edge")
        XCTAssertEqual(graph.lines, 3)
        XCTAssertEqual(graph.summary, "The graph.")
        XCTAssertEqual(catalog.files.first { $0.title == "Graph+Update.swift" }?.subtitle, "ext Graph")
        XCTAssertEqual(Set(catalog.references.map { "\($0.from)->\($0.to):\($0.label)" }),
                       ["file_Graph_Graph->file_Node_Node:Node", "file_Node_Node->file_Graph_Graph:Graph",
                        "file_Graph_Graph_Update->file_Node_Node:Node", "file_Graph_Graph_Update->file_Graph_Graph:Graph"])

        let nodes = FrameworkCatalogGenerator.nodes(for: catalog)
        XCTAssertEqual(nodes.map(\.id), catalog.files.map(\.id))
        XCTAssertEqual(nodes.first { $0.id == "file_Graph_Graph" }?.perfBadge, "3 lines")
        XCTAssertEqual(nodes.first { $0.id == "file_Node_Node" }?.layer, .storageSoA)

        // The app's catalog is generated from the framework's own sources; no hand-written data remains.
        let framework = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("../../AttributeGraph/Sources/SwiftAttributeGraph")
        XCTAssertEqual(FullFrameworkCatalog.catalog, try FrameworkCatalogGenerator.catalog(directory: framework, project: "SwiftAttributeGraph"))
        XCTAssertFalse(FullFrameworkCatalog.makeNodes().isEmpty)
        XCTAssertEqual(FullFrameworkCatalog.layer(for: "Comparison"), .comparison)
        XCTAssertEqual(Set(FullFrameworkCatalog.makeNodes().map(\.moduleName)), Set(FullFrameworkCatalog.modules))
        let ids = Set(FullFrameworkCatalog.makeNodes().map(\.id))
        XCTAssertTrue(FullFrameworkCatalog.makeEdges().allSatisfy { ids.contains($0.from) && ids.contains($0.to) })
    }
}
