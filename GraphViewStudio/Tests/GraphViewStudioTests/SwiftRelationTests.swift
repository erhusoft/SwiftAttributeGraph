import XCTest
@testable import GraphViewStudio

/// Conformance and inheritance as written in inheritance clauses, checked on fixtures and against the compiler's
/// symbol graph (`conformsTo`, `inheritsFrom`).
@MainActor
final class SwiftRelationTests: XCTestCase {
    private let path = "Sources/Demo/Shapes.swift"
    private let source = """
    protocol Shape: Sendable { func area() -> Double }
    protocol Solid: Shape {}
    class Base {}
    final class Cube: Base, Solid, @unchecked Sendable { func area() -> Double { 6 } }
    struct Flags: OptionSet { let rawValue: Int }
    enum Axis: UInt8, CaseIterable { case x, y }
    enum Mode { case on, off }
    enum Payload { case value(Int) }
    struct Point {}
    extension Point: Hashable, CustomStringConvertible { var description: String { "" } }
    extension Array: Shape where Element == Int { func area() -> Double { 0 } }
    func helper() { struct Local: Equatable {} }
    """

    private func resolver() throws -> SwiftCallResolver {
        SwiftCallResolver(files: [try SwiftDeclarationScanner.scan(source: source, path: path)])
    }

    private func relations() throws -> [SwiftRelation] { try resolver().relations() }

    func testInheritanceClausesBecomeConformanceOrInheritance() throws {
        let found = try relations().map { "\($0.source) \($0.kind.rawValue) \($0.target)\($0.isProjectType ? "" : " (external)")" }
        XCTAssertEqual(found.sorted(), [
            "Array conforms Shape",
            "Axis conforms CaseIterable (external)",
            "Cube conforms Sendable (external)",
            "Cube conforms Solid",
            "Cube inherits Base",
            "Flags conforms OptionSet (external)",
            "Point conforms CustomStringConvertible (external)",
            "Point conforms Hashable (external)",
            "Shape conforms Sendable (external)",
            "Solid conforms Shape",
        ], "A raw type (UInt8) is no relation; local types are left out")
        let point = try XCTUnwrap(try relations().first { $0.target == "Hashable" })
        XCTAssertEqual(point.line, 10, "Where it is written: the extension")
    }

    func testRelationsAreFilterableLinksInTheMap() throws {
        let document = try SwiftCodeGraphSource.document(sources: [path: source], project: "Demo")
        XCTAssertTrue(Set(document.linkTypes.map(\.id)).isSuperset(of: ["conforms", "inherits", "extends"]))
        func node(_ label: String, _ type: String) throws -> GraphNode {
            try XCTUnwrap(document.nodes.first { $0.label == label && $0.type == type }, "\(type) \(label)")
        }
        func linked(_ from: GraphNode, _ to: GraphNode, _ type: String) -> Bool {
            document.links.contains { $0.from == from.id && $0.to == to.id && $0.type == type }
        }
        let cube = try node("Cube", "class")
        XCTAssertTrue(linked(cube, try node("Base", "class"), "inherits"))
        XCTAssertTrue(linked(cube, try node("Solid", "protocol"), "conforms"))
        XCTAssertTrue(linked(try node("Solid", "protocol"), try node("Shape", "protocol"), "conforms"))
        // Types from outside the project are nodes of their own type, so "what is Hashable" can be asked.
        let hashable = try node("Hashable", "external")
        XCTAssertNil(hashable.source)
        XCTAssertTrue(linked(try node("Point", "struct"), hashable, "conforms"), "A conformance in an extension belongs to the type")
        XCTAssertTrue(linked(try node("extension Array", "extension"), try node("Shape", "protocol"), "conforms"),
                      "Array has no node of its own: its extension carries the conformance")
        XCTAssertEqual(document.nodes.filter { $0.type == "external" }.map(\.label).sorted(),
                       ["CaseIterable", "CustomStringConvertible", "Hashable", "OptionSet", "Sendable"])

        let map = try ProjectMap(document: document)
        XCTAssertEqual(GraphDocument(map: map), document)
        let display = ProjectGraphDisplay(map: map)
        XCTAssertTrue(display.defaultHiddenTypes.contains("external"))
        XCTAssertFalse(display.graph().nodes.contains { $0.subtitle == "External Type" }, "The files view shows only files")

        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "SwiftRelationTests")!
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        try controller.loadProjectMap(map)
        XCTAssertTrue(controller.hiddenLinkTypes.isEmpty)
        XCTAssertTrue(controller.canvas.edges.contains { $0.from == cube.id && $0.label == "conforms" })
        controller.graphOptions.loadViewIfNeeded()
        let row = try XCTUnwrap(controller.graphOptions.linkTypeRow(named: "Conforms"))
        XCTAssertEqual(row.count, document.links.filter { $0.type == "conforms" }.count)
        row.performClick(nil)
        XCTAssertEqual(controller.hiddenLinkTypes, ["conforms"])
        XCTAssertFalse(controller.canvas.edges.contains { $0.label == "conforms" })
        XCTAssertTrue(controller.canvas.edges.contains { $0.from == cube.id && $0.label == "inherits" })
        controller.setLinkType("conforms", hidden: false)
        XCTAssertTrue(controller.canvas.edges.contains { $0.label == "conforms" })
    }

    /// A symbol graph with what the compiler reports for the fixture: what is written, plus what it infers.
    private func oracleJSON() -> Data {
        func symbol(_ kind: String, _ name: String) -> String {
            #"{"kind":{"identifier":"swift.\#(kind)"},"identifier":{"precise":"s:\#(name)"},"pathComponents":["\#(name)"]}"#
        }
        func relation(_ kind: String, _ source: String, _ target: String) -> String {
            let isInternal = ["Shape", "Solid", "Base"].contains(target)
            return #"{"kind":"\#(kind)","source":"s:\#(source)","target":"\#(isInternal ? "s:" + target : "s:external" + target)"\#(isInternal ? "" : #","targetFallback":"Swift.\#(target)""#)}"#
        }
        let symbols = [symbol("protocol", "Shape"), symbol("protocol", "Solid"), symbol("class", "Base"), symbol("class", "Cube"),
                       symbol("struct", "Flags"), symbol("enum", "Axis"), symbol("enum", "Mode"), symbol("enum", "Payload"),
                       symbol("struct", "Point")]
        let relations = [
            relation("conformsTo", "Shape", "Sendable"), relation("conformsTo", "Solid", "Shape"),
            relation("conformsTo", "Solid", "Sendable"),                                     // implied by Shape
            relation("inheritsFrom", "Cube", "Base"), relation("conformsTo", "Cube", "Solid"),
            relation("conformsTo", "Cube", "Shape"),                                         // implied by Solid
            relation("conformsTo", "Cube", "Sendable"),
            relation("conformsTo", "Flags", "OptionSet"), relation("conformsTo", "Flags", "SetAlgebra"),
            relation("conformsTo", "Flags", "RawRepresentable"), relation("conformsTo", "Flags", "Equatable"),
            relation("conformsTo", "Flags", "ExpressibleByArrayLiteral"),                    // OptionSet's refinements
            relation("conformsTo", "Flags", "Sendable"), relation("conformsTo", "Flags", "BitwiseCopyable"),  // inferred
            relation("conformsTo", "Axis", "CaseIterable"), relation("conformsTo", "Axis", "RawRepresentable"),
            relation("conformsTo", "Axis", "Equatable"), relation("conformsTo", "Axis", "Hashable"),  // raw value
            relation("conformsTo", "Mode", "Equatable"), relation("conformsTo", "Mode", "Hashable"),  // no payloads
            relation("conformsTo", "Point", "Hashable"), relation("conformsTo", "Point", "Equatable"),
            relation("conformsTo", "Point", "CustomStringConvertible"),
            relation("conformsTo", "Point", "Forgotten"),                                    // must be reported
        ]
        return Data(#"{"symbols":[\#(symbols.joined(separator: ","))],"relationships":[\#(relations.joined(separator: ","))]}"#.utf8)
    }

    func testComparisonExplainsWhatTheCompilerInfers() throws {
        let oracle = try SymbolGraphOracle.relations(from: oracleJSON())
        XCTAssertEqual(oracle.count, 24)
        XCTAssertEqual(oracle.first { $0.source == "Solid" && $0.target == "Shape" }?.kind, .conforms)
        XCTAssertEqual(oracle.first { $0.source == "Cube" && $0.target == "Base" }?.kind, .inherits)
        let report = SymbolGraphOracle.compare(relations: try relations(), enums: try resolver().enumFacts(), oracle: oracle)
        XCTAssertEqual(report.missing.map { "\($0.source) \($0.target)" }, ["Point Forgotten"])
        XCTAssertEqual(report.extra.map { "\($0.source) \($0.target)" }, ["Array Shape"],
                       "This fixture's symbol graph leaves out the extension of Array on purpose")
        XCTAssertEqual(report.matched, 9)
        // implied: Solid → Sendable, Cube → Shape, OptionSet's four, Hashable's Equatable. inferred: Flags' Sendable and
        // BitwiseCopyable. automaticEnum: Axis' RawRepresentable, Equatable, Hashable; Mode's Equatable, Hashable.
        XCTAssertEqual(report.explained, [.implied: 7, .inferred: 2, .automaticEnum: 5])
        XCTAssertFalse(report.isClean)
    }

    /// All of SwiftAttributeGraph against the compiler; see `SymbolGraphOracleTests` for producing the symbol graph.
    func testRelationsAgreeWithTheCompilerOnSwiftAttributeGraph() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_ORACLE"] == "1", "Set GVS_ORACLE=1 to compare with the compiler")
        let root = SourceDocumentation().root
        let oracle = try SymbolGraphOracle.relations(directory: root.appendingPathComponent(".build/arm64-apple-macosx/symbolgraph"),
                                                     module: "SwiftAttributeGraph")
        let directory = try ProjectMapGenerator.sourceDirectory(root: root)
        var files: [[SwiftDeclaration]] = []
        for (path, source) in try SwiftCodeGraphSource.readSources(in: directory, project: "SwiftAttributeGraph").sorted(by: { $0.key < $1.key }) {
            files.append(try SwiftDeclarationScanner.scan(source: source, path: path))
        }
        let resolver = SwiftCallResolver(files: files)
        let report = SymbolGraphOracle.compare(relations: resolver.relations(), enums: resolver.enumFacts(), oracle: oracle)
        print("GVS_ORACLE relations " + report.summary)
        for line in report.details.prefix(60) { print("GVS_ORACLE   " + line) }
        XCTAssertTrue(report.isClean, report.summary)
    }
}
