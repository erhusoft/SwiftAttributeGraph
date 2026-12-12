import XCTest
@testable import GraphViewStudio

/// The compiler's symbol graph as the oracle for the declaration scanner: every symbol the compiler reports must be
/// found by the scanner, and every declaration the scanner finds must be one the compiler reports, unless the
/// difference has a known reason (a synthesized symbol, an implicit initializer, an extension block, a local
/// declaration or an inactive `#if` branch).
@MainActor
final class SymbolGraphOracleTests: XCTestCase {
    private let path = "Sources/Demo/Fixture.swift"

    private let source = """
    struct Point {
        var x = 0
        private var hidden = 1
        func moved(by d: Int) {}
        enum Axis { case diagonal(Int) }
        #if NEVER
        func ghost() {}
        #endif
    }
    extension Point { static func make() -> Point { Point() } }
    func outer() { func local() {} }
    final class Holder { deinit {} }
    struct Lease { let id: Int }
    extension Lease { init(raw: Int) { id = raw } }
    """

    /// A symbol as `swift package dump-symbol-graph` writes it; `line` is 1-based here, 0-based in the file.
    private func symbol(_ kind: String, _ components: [String], line: Int?, precise: String? = nil) -> String {
        let location = line.map { #","location":{"uri":"file:///Users/me/My%20Project/Sources/Demo/Fixture.swift","position":{"line":\#($0 - 1),"character":4}}"# } ?? ""
        let names = components.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"kind":{"identifier":"swift.\#(kind)"},"identifier":{"precise":"\#(precise ?? "s:" + components.joined())"},"pathComponents":[\#(names)]\#(location)}"#
    }

    private func oracleJSON() -> Data {
        let symbols = [
            symbol("struct", ["Point"], line: 1),
            // `x` is missing on purpose: the scanner's `x` must show up as an extra declaration.
            symbol("property", ["Point", "hidden"], line: nil),                       // private: no location
            symbol("method", ["Point", "moved(by:)"], line: 4),
            symbol("enum", ["Point", "Axis"], line: 5),
            symbol("enum.case", ["Point", "Axis", "diagonal(_:)"], line: 5),          // cases carry their labels
            symbol("init", ["Point", "init(x:hidden:)"], line: nil),                 // implicit memberwise init
            symbol("method", ["Point", "!=(_:_:)"], line: nil, precise: "s:SQsE2neoiySbx_xtFZ::SYNTHESIZED::s:Point"),
            symbol("type.method", ["Point", "make()"], line: 10),
            symbol("func", ["outer()"], line: 11),
            symbol("method", ["Point", "forgotten()"], line: 4),                     // the scanner must report it missing
            symbol("class", ["Holder"], line: 12),                                   // its deinit is not a symbol
            symbol("struct", ["Lease"], line: 13),
            symbol("property", ["Lease", "id"], line: 13),
            symbol("init", ["Lease", "init(raw:)"], line: 14),
            symbol("init", ["Lease", "init(id:)"], line: nil),                       // kept: the other init is in an extension
        ]
        return Data(#"{"symbols":[\#(symbols.joined(separator: ","))],"relationships":[]}"#.utf8)
    }

    func testComparisonClassifiesEveryDifference() throws {
        let oracle = try SymbolGraphOracle.symbols(from: oracleJSON())
        XCTAssertEqual(oracle.first { $0.qualifiedName == "Point" }?.path, path, "Paths are made relative to Sources/")
        XCTAssertEqual(oracle.first { $0.qualifiedName == "Point" }?.line, 1, "Lines become 1-based")
        let declarations = try SwiftDeclarationScanner.scan(source: source, path: path)
        let report = SymbolGraphOracle.compare(declarations: declarations, oracle: oracle)

        XCTAssertEqual(report.missing.map(\.qualifiedName), ["Point.forgotten()"])
        XCTAssertEqual(report.extra.map(\.qualifiedName), ["Point.x"])
        XCTAssertEqual(report.matched, 11, "Point, hidden (by name), moved, Axis, diagonal, make, outer, Holder, Lease, id, init(raw:)")
        XCTAssertEqual(report.explained, [
            .synthesized: 1, .implicitInitializer: 2, .extensionBlock: 2, .local: 1, .conditionalBranch: 1, .deinitializer: 1,
        ])
        XCTAssertTrue(report.staticMismatches.isEmpty)
        XCTAssertFalse(report.isClean)
        XCTAssertTrue(report.summary.contains("missing 1"), report.summary)
    }

    func testStaticnessIsCompared() throws {
        let oracle = try SymbolGraphOracle.symbols(from: Data(#"{"symbols":[\#(symbol("method", ["make()"], line: 1))],"relationships":[]}"#.utf8))
        let declarations = try SwiftDeclarationScanner.scan(source: "static func make() {}", path: path)
        let report = SymbolGraphOracle.compare(declarations: declarations, oracle: oracle)
        XCTAssertEqual(report.matched, 1)
        XCTAssertEqual(report.staticMismatches.map(\.qualifiedName), ["make()"])
    }

    /// The scanner against the compiler on all of SwiftAttributeGraph. Produce the symbol graph first:
    /// `cd AttributeGraph && swift package dump-symbol-graph --minimum-access-level private`, then run with
    /// `GVS_ORACLE=1`.
    func testScannerAgreesWithTheCompilerOnSwiftAttributeGraph() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_ORACLE"] == "1", "Set GVS_ORACLE=1 to compare with the compiler")
        let root = SourceDocumentation().root
        let graphs = root.appendingPathComponent(".build/arm64-apple-macosx/symbolgraph")
        let oracle = try SymbolGraphOracle.symbols(directory: graphs, module: "SwiftAttributeGraph")
        let directory = try ProjectMapGenerator.sourceDirectory(root: root)
        var declarations: [SwiftDeclaration] = []
        for (path, source) in try SwiftCodeGraphSource.readSources(in: directory, project: "SwiftAttributeGraph").sorted(by: { $0.key < $1.key }) {
            declarations += try SwiftDeclarationScanner.scan(source: source, path: path)
        }
        let report = SymbolGraphOracle.compare(declarations: declarations, oracle: oracle)
        print("GVS_ORACLE " + report.summary)
        for line in report.details.prefix(80) { print("GVS_ORACLE   " + line) }
        XCTAssertTrue(report.isClean, report.summary)
    }
}
