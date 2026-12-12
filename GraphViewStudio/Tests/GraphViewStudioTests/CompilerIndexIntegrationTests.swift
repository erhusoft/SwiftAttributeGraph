import XCTest
@testable import GraphViewStudio

/// The compiler step for real: the fixture of ``CompilerCallIndexTests`` is written as a Swift package, built with
/// indexing and read with IndexStoreDB. Slow (it runs `swift build`), so skipped unless `GVS_INDEX_TESTS=1`:
///
///     GVS_INDEX_TESTS=1 swift test --filter CompilerIndexIntegrationTests
///
/// Builds go to `GVS_INDEX_SCRATCH` when it is set, else to the temporary folder.
@MainActor
final class CompilerIndexIntegrationTests: XCTestCase {
    static var scratch: URL {
        if let path = ProcessInfo.processInfo.environment["GVS_INDEX_SCRATCH"] {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("gvs-index-scratch", isDirectory: true)
    }

    private func skipUnlessEnabled() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_INDEX_TESTS"] == "1", "Set GVS_INDEX_TESTS=1 to build with the compiler")
    }

    private func writePackage() throws -> (root: URL, directory: URL) {
        let root = Self.scratch.appendingPathComponent("fixture-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Fix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Fix", targets: [.target(name: "Fix")])
        """.write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        for (name, source) in CompilerCallIndexTests.fixture {
            try source.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return (root, directory)
    }

    private func certainCalls(_ document: GraphDocument) -> Set<String> {
        let labels = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, "\($0.label)@\($0.source?.line ?? 0)") })
        return Set(document.links.filter { $0.type == GraphBuiltins.calls.id }.map {
            "\(labels[$0.from]!) -> \(labels[$0.to]!) [\($0.label ?? GraphBuiltins.callLabel)]"
        })
    }

    func testTheCompilerResolvesEveryCallOfTheFixtureExactly() throws {
        try skipUnlessEnabled()
        let package = try writePackage()
        defer { try? FileManager.default.removeItem(at: package.root) }
        let provider = IndexStoreCallIndexProvider(scratchRoot: Self.scratch.appendingPathComponent("builds"))
        let start = Date()
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(package.directory, callIndex: provider)
        print("GVS_INDEX fixture analyzed with the compiler in \(String(format: "%.2f", Date().timeIntervalSince(start))) s")
        XCTAssertEqual(analysis.callResolution, CallResolution(source: .compiler))
        XCTAssertEqual(certainCalls(analysis.document), [
            "run@1 -> add@2 [call]", "run@1 -> add@3 [call]", "run@1 -> draw@4 [call]", "run@1 -> area@1 [call]",
            "useStore@8 -> map@4 [call]", "draw@5 -> draw@4 [call]",
        ])
        let run = try XCTUnwrap(analysis.document.nodes.first { $0.label == "run" })
        XCTAssertEqual(run.properties["unresolvedCalls"], ["map", "sorted"], "The standard library's map makes no link")

        // The hand-written index of the fast tests says the same as the compiler.
        var cache = SwiftScanCache()
        let fake = try SwiftCodeGraphSource.mappedDocument(sources: CompilerCallIndexTests.sources, project: "Fix", cache: &cache,
                                                           calls: CompilerCallIndexTests.fakeIndex).document
        XCTAssertEqual(certainCalls(fake), certainCalls(analysis.document))

        // A second analysis reuses the build.
        let warm = Date()
        XCTAssertEqual(try ProjectMapGenerator.analyzeSwiftDirectory(package.directory, callIndex: provider).document, analysis.document)
        print("GVS_INDEX fixture analyzed again in \(String(format: "%.2f", Date().timeIntervalSince(warm))) s")
    }

    func testABuildThatFailsFallsBackToSyntax() throws {
        try skipUnlessEnabled()
        let package = try writePackage()
        defer { try? FileManager.default.removeItem(at: package.root) }
        try "func broken() -> Int { \"not an Int\" }".write(to: package.directory.appendingPathComponent("Broken.swift"),
                                                          atomically: true, encoding: .utf8)
        let provider = IndexStoreCallIndexProvider(scratchRoot: Self.scratch.appendingPathComponent("builds"))
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(package.directory, callIndex: provider)
        XCTAssertEqual(analysis.callResolution?.source, .syntax)
        XCTAssertEqual(analysis.callResolution?.note?.hasPrefix("the build failed"), true, analysis.callResolution?.note ?? "")
        XCTAssertEqual(analysis.document, try ProjectMapGenerator.analyzeSwiftDirectory(package.directory).document)
    }
}
