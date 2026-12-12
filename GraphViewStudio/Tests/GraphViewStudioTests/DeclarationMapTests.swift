import AppKit
import XCTest
@testable import GraphViewStudio

/// Declarations in the map: every declaration the scanner verifies becomes a node of its own type, nested by
/// `contains` links (file → type → member), with `extends` links from extensions to the types they extend. Detail
/// types start hidden and are filtered per type.
@MainActor
final class DeclarationMapTests: XCTestCase {
    private let sources = [
        "Sources/Demo/Point.swift": """
        /// A point.
        struct Point: Equatable {
            var x = 0
            init(x: Int) { self.x = x; normalize(); print(x) }
            func moved(by delta: Int) -> Point { func clamp() {}; render(); [1].render(); return self }
            enum Axis { case horizontal, vertical }
        }
        func normalize() {}
        """,
        "Sources/Demo/Point+Text.swift": """
        extension Point: CustomStringConvertible {
            var description: String { "Point" }
            func render() { normalize() }
        }
        extension Array { func render() {} }
        """,
    ]

    private func document() throws -> GraphDocument {
        try SwiftCodeGraphSource.document(sources: sources, project: "Demo")
    }

    private func node(_ document: GraphDocument, _ type: String, _ label: String) throws -> GraphNode {
        try XCTUnwrap(document.nodes.first { $0.type == type && $0.label == label }, "\(type) \(label)")
    }

    private func hasLink(_ document: GraphDocument, _ from: GraphNode, _ to: GraphNode, _ type: String) -> Bool {
        document.links.contains { $0.from == from.id && $0.to == to.id && $0.type == type }
    }

    func testEveryDeclarationIsANodeOfItsOwnType() throws {
        let document = try document()
        XCTAssertEqual(Set(document.nodeTypes.map(\.id)),
                       ["file", "struct", "enum", "extension", "function", "initializer", "property", "case", "external"],
                       "Only the types in use are declared; Equatable and CustomStringConvertible are external")
        XCTAssertEqual(Set(document.linkTypes.map(\.id)), ["contains", "calls", "extends", "conforms"])
        XCTAssertEqual(document.nodes.filter { $0.type == "property" }.map(\.label).sorted(), ["description", "x"])
        XCTAssertEqual(document.nodes.filter { $0.type == "case" }.map(\.label).sorted(), ["horizontal", "vertical"])
        XCTAssertEqual(try node(document, "initializer", "init(x:)").source, GraphSourceLocation(path: "Sources/Demo/Point.swift", line: 4))
        XCTAssertEqual(try node(document, "struct", "Point").summary, "A point.")
        XCTAssertEqual(try node(document, "struct", "Point").properties["inherits"], ["Equatable"])
        XCTAssertEqual(try node(document, "extension", "extension Point").properties["inherits"], ["CustomStringConvertible"])
        XCTAssertEqual(Set(document.nodes.map(\.id)).count, document.nodes.count)
        XCTAssertNoThrow(try document.validate())
    }

    func testDeclarationsNestFileTypeMemberAndExtensionsLinkToTheirType() throws {
        let document = try document()
        let file = try node(document, "file", "Point.swift")
        let point = try node(document, "struct", "Point")
        let axis = try node(document, "enum", "Axis")
        let moved = try node(document, "function", "moved")
        let clamp = try node(document, "function", "clamp")
        let extensionNode = try node(document, "extension", "extension Point")
        let description = try node(document, "property", "description")
        XCTAssertTrue(hasLink(document, file, point, "contains"))
        XCTAssertTrue(hasLink(document, point, moved, "contains"))
        XCTAssertTrue(hasLink(document, point, axis, "contains"))
        XCTAssertTrue(hasLink(document, axis, try node(document, "case", "horizontal"), "contains"))
        XCTAssertTrue(hasLink(document, moved, clamp, "contains"), "A local function belongs to its function")
        XCTAssertFalse(hasLink(document, file, moved, "contains"), "Members are not linked to the file directly")
        XCTAssertTrue(hasLink(document, extensionNode, description, "contains"), "Members written in an extension belong to it")
        XCTAssertTrue(hasLink(document, extensionNode, point, "extends"))
        XCTAssertTrue(hasLink(document, try node(document, "file", "Point+Text.swift"), extensionNode, "contains"))
        let arrayExtension = try node(document, "extension", "extension Array")
        XCTAssertFalse(document.links.contains { $0.from == arrayExtension.id && $0.type == "extends" },
                       "A type outside the project has no node to extend")
        let initializer = try node(document, "initializer", "init(x:)")
        XCTAssertTrue(hasLink(document, initializer, try node(document, "function", "normalize"), "calls"),
                      "Initializers make calls too")

        // The app's map keeps all of it.
        let map = try ProjectMap(document: document)
        XCTAssertEqual(GraphDocument(map: map), document)
    }

    func testDetailTypesStartHiddenAndEachTypeCanBeShown() throws {
        let map = try ProjectMap(document: document())
        let display = ProjectGraphDisplay(map: map)
        XCTAssertEqual(display.defaultHiddenTypes, ["property", "case", "initializer", "external"])
        let all = display.graph(allNodes: true).nodes
        let filtered = display.graph(allNodes: true, hiddenTypes: display.defaultHiddenTypes)
        XCTAssertEqual(filtered.nodes.count, all.count - 7, "Two properties, two cases, an initializer, two external types")
        XCTAssertFalse(filtered.nodes.contains { $0.subtitle == "Property" })
        let ids = Set(filtered.nodes.map(\.id))
        XCTAssertTrue(filtered.edges.allSatisfy { ids.contains($0.from) && ids.contains($0.to) })

        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "DeclarationMapTests")!
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        try controller.loadProjectMap(map)
        XCTAssertEqual(controller.hiddenNodeTypes, ["property", "case", "initializer", "external"])
        XCTAssertEqual(controller.canvas.nodes.count, filtered.nodes.count)
        XCTAssertEqual(controller.nodeTypeCounts.first { $0.type.id == "property" }?.count, 2)
        controller.setNodeType("property", hidden: false)
        XCTAssertEqual(controller.canvas.nodes.filter { $0.subtitle == "Property" }.count, 2)
        controller.setNodeType("struct", hidden: true)
        XCTAssertFalse(controller.canvas.nodes.contains { $0.subtitle == "Struct" })

        // The options popover lists the types with their counts and toggles them.
        let options = controller.graphOptions
        options.loadViewIfNeeded()
        let row = try XCTUnwrap(options.nodeTypeRow(named: "Case"))
        XCTAssertEqual(row.count, 2)
        row.performClick(nil)
        XCTAssertTrue(controller.canvas.nodes.contains { $0.subtitle == "Case" })
        XCTAssertFalse(controller.hiddenNodeTypes.contains("case"))

        // The files view still shows only files.
        controller.showProjectFiles()
        XCTAssertTrue(controller.canvas.visibleNodes.allSatisfy { $0.subtitle == "File" })
    }

    func testInspectorListsWhatANodeContainsAndCallersOfInitializers() throws {
        let map = try ProjectMap(document: document())
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "DeclarationMapTests")!
        controller.loadViewIfNeeded()
        try controller.loadProjectMap(map)
        let point = try XCTUnwrap(map.nodes.first { $0.type == "struct" && $0.name == "Point" })
        controller.canvas.selectNode(point.id)
        XCTAssertEqual(Set(controller.graphState.inspector.functions.map(\.name)), ["x", "init(x:)", "moved", "Axis"])
        XCTAssertTrue(controller.inspectorText.contains("CONTAINS · 4"), controller.inspectorText)
        let normalize = try XCTUnwrap(map.nodes.first { $0.name == "normalize" })
        controller.canvas.selectNode(normalize.id)
        XCTAssertEqual(Set(controller.graphState.inspector.projectCallers.map(\.name)), ["init(x:)", "render"])
    }

    func testDeletingAFileRemovesEveryDeclarationInIt() throws {
        let document = try StudioMapDocument.generated(ProjectMap(document: self.document()))
        let file = try XCTUnwrap(document.map.nodes.first { $0.kind == .file && $0.path == "Sources/Demo/Point+Text.swift" })
        try document.removeNode(file.id)
        XCTAssertFalse(document.map.nodes.contains { $0.path == "Sources/Demo/Point+Text.swift" })
        XCTAssertTrue(document.map.nodes.contains { $0.name == "Point" })
        XCTAssertNoThrow(try document.map.validate())
    }

    func testStatisticsMeasureDeclarationsAndCallAmbiguity() throws {
        let display = ProjectGraphDisplay(map: try ProjectMap(document: document()))
        let statistics = display.statistics
        XCTAssertEqual(statistics.declarations, 14, "Everything but the two files")
        XCTAssertEqual(statistics.count(of: "function"), 5)
        // init → normalize and render → normalize are certain; inside Point, `render()` is Point's own; `[1].render()`
        // is called on an array literal, so it is the `render` of `extension Array`, certain too.
        XCTAssertEqual(statistics.callLinks, 4)
        XCTAssertEqual(statistics.ambiguousCallLinks, 0)
        XCTAssertEqual(statistics.unresolvedCalls, 1, "print")
        XCTAssertTrue(statistics.caption.contains("14 declarations"), statistics.caption)
    }
}
