import AppKit
import XCTest
@testable import GraphViewStudio

/// Phase 4: open a declaration in Xcode, the shortest path between two nodes, and re-analysis when sources change.
@MainActor
final class PhaseFourTests: XCTestCase {
    private let sources = [
        "Sources/Demo/Chain.swift": """
        func a() { b() }
        func b() { c() }
        func c() { d() }
        func d() {}
        func lonely() {}
        """,
        "Sources/Demo/Other.swift": "struct Box { func open() { d() } }",
    ]

    private func makeController(_ map: ProjectMap) throws -> GraphStudioViewController {
        let controller = GraphStudioViewController()
        controller.preferences = UserDefaults(suiteName: "PhaseFourTests")!
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        try controller.loadProjectMap(map)
        return controller
    }

    private func id(_ map: ProjectMap, _ name: String) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name && $0.kind != .file }).id
    }

    // MARK: Shortest path

    func testShortestPathFollowsLinksAndFallsBackToEitherDirection() {
        let links = [("a", "b"), ("b", "c"), ("c", "d"), ("a", "x"), ("x", "y"), ("y", "d"), ("e", "d")]
        XCTAssertEqual(GraphPathFinder.shortestPath(from: "a", to: "d", links: links), .init(nodes: ["a", "b", "c", "d"], followsDirection: true),
                       "Ties go to the link listed first")
        XCTAssertEqual(GraphPathFinder.shortestPath(from: "d", to: "e", links: links), .init(nodes: ["d", "e"], followsDirection: false))
        XCTAssertNil(GraphPathFinder.shortestPath(from: "a", to: "z", links: links))
        XCTAssertEqual(GraphPathFinder.shortestPath(from: "a", to: "a", links: links)?.nodes, ["a"])
    }

    func testShortestPathOnAVeryLongChainUsesNoRecursion() {
        let count = 200_000
        let links = (0..<count).map { ("n\($0)", "n\($0 + 1)") }
        XCTAssertEqual(GraphPathFinder.shortestPath(from: "n0", to: "n\(count)", links: links)?.nodes.count, count + 1)
    }

    func testThePathBetweenTwoSelectedNodesIsShownAndListed() throws {
        let map = try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "Demo"))
        let controller = try makeController(map)
        let a = try id(map, "a"), d = try id(map, "d")
        controller.canvas.selectNode(a)
        controller.startPathFromSelection()
        XCTAssertEqual(controller.pathStartID, a)
        controller.canvas.selectNode(d)
        let path = try XCTUnwrap(controller.currentPath)
        XCTAssertEqual(path.nodes, [a, try id(map, "b"), try id(map, "c"), d])
        XCTAssertTrue(path.followsDirection)
        XCTAssertEqual(controller.forceGraph.highlightedPath, path.nodes)
        XCTAssertTrue(controller.inspectorText.contains("PATH · 3 hops"), controller.inspectorText)
        controller.canvas.selectNode(try id(map, "lonely"))
        XCTAssertNil(controller.currentPath)
        XCTAssertTrue(controller.inspectorText.contains("No path"), controller.inspectorText)
        controller.clearPath()
        XCTAssertNil(controller.pathStartID)
        XCTAssertTrue(controller.forceGraph.highlightedPath.isEmpty)
    }

    // MARK: Open in Xcode

    func testOpenInXcodeRunsXedAtTheDeclarationsLine() throws {
        XCTAssertEqual(SourceOpener.fileURL(for: "Sources/Demo/Sub/Chain.swift", project: "Demo", sourceDirectory: "/Code/Demo/Sources/Demo")?.path,
                       "/Code/Demo/Sources/Demo/Sub/Chain.swift")
        XCTAssertNil(SourceOpener.fileURL(for: "Sources/Demo/Chain.swift", project: "Demo", sourceDirectory: nil))
        XCTAssertEqual(SourceOpener.arguments(file: URL(fileURLWithPath: "/a b/C.swift"), line: 4), ["--line", "4", "/a b/C.swift"])
        XCTAssertEqual(SourceOpener.arguments(file: URL(fileURLWithPath: "/C.swift"), line: nil), ["/C.swift"])

        var map = try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "Demo"))
        map.sourceDirectory = "/Code/Demo/Sources/Demo"
        let controller = try makeController(map)
        var runs: [[String]] = []
        controller.sourceOpener.run = { runs.append($0) }
        XCTAssertTrue(controller.openInXcode(try id(map, "c")))
        XCTAssertEqual(runs, [["--line", "3", "/Code/Demo/Sources/Demo/Chain.swift"]])
        controller.canvas.selectNode(try id(map, "open"))
        XCTAssertNotNil(controller.inspectorButton(titled: "Open in Xcode"))
        controller.forceGraph.onNodeCommandClicked?(try id(map, "open"))
        XCTAssertEqual(runs.last, ["--line", "1", "/Code/Demo/Sources/Demo/Other.swift"], "⌘-click opens it too")
    }

    // MARK: Re-analysis

    func testOnlyChangedFilesAreParsedAgain() throws {
        var cache = SwiftScanCache()
        let first = try SwiftCodeGraphSource.document(sources: sources, project: "Demo", cache: &cache)
        XCTAssertEqual(cache.lastRun, .init(parsed: 2, reused: 0))
        var changed = sources
        changed["Sources/Demo/Other.swift"] = "struct Box { func open() { a() } }"
        let second = try SwiftCodeGraphSource.document(sources: changed, project: "Demo", cache: &cache)
        XCTAssertEqual(cache.lastRun, .init(parsed: 1, reused: 1))
        XCTAssertEqual(second, try SwiftCodeGraphSource.document(sources: changed, project: "Demo"), "The cache changes nothing in the result")
        XCTAssertNotEqual(first, second)
        changed.removeValue(forKey: "Sources/Demo/Other.swift")
        _ = try SwiftCodeGraphSource.document(sources: changed, project: "Demo", cache: &cache)
        XCTAssertEqual(cache.lastRun, .init(parsed: 0, reused: 1))
        XCTAssertEqual(cache.count, 1, "A deleted file leaves the cache")
    }

    func testAnUpdatedMapKeepsPositionsHandDrawnNodesAndAppearance() throws {
        var previous = try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "Demo"))
        let b = try id(previous, "b")
        let index = try XCTUnwrap(previous.nodes.firstIndex { $0.id == b })
        previous.nodes[index].x = 120
        previous.nodes[index].y = -40
        previous.nodes[index].colorHex = "#FF0000"
        previous.nodes.append(.init(id: "note", kind: .custom, name: "Remember", path: "", line: nil, documentation: nil,
                                    inputs: [], output: nil, unresolvedCalls: []))
        previous.edges.append(.init(from: "note", to: b, kind: .connection, label: "see"))
        previous.nodeTypes = previous.resolvedNodeTypes.map { type in
            var type = type
            if type.id == "function" { type.colorHex = "#00FF00" }
            return type
        }
        var changed = sources
        changed["Sources/Demo/Chain.swift"]! += "\nfunc e() {}"
        let generated = try ProjectMap(document: SwiftCodeGraphSource.document(sources: changed, project: "Demo"))
        let updated = previous.updated(with: generated)
        XCTAssertTrue(updated.nodes.contains { $0.name == "e" })
        let kept = try XCTUnwrap(updated.nodes.first { $0.id == b })
        XCTAssertEqual(kept.x, 120)
        XCTAssertEqual(kept.colorHex, "#FF0000")
        XCTAssertTrue(updated.nodes.contains { $0.id == "note" })
        XCTAssertTrue(updated.edges.contains { $0.from == "note" && $0.to == b })
        XCTAssertEqual(updated.resolvedNodeTypes.first { $0.id == "function" }?.colorHex, "#00FF00")
        XCTAssertNoThrow(try updated.validate())
    }

    func testTheWatcherReportsChangedSwiftFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let changed = expectation(description: "change")
        var paths: [String] = []
        let watcher = SourceWatcher(directory: directory, latency: 0.1) { changedPaths in
            paths += changedPaths
            if paths.contains(where: { $0.hasSuffix("New.swift") }) { changed.fulfill() }
        }
        watcher.start()
        defer { watcher.stop() }
        try "func x() {}".write(to: directory.appendingPathComponent("New.swift"), atomically: true, encoding: .utf8)
        try "notes".write(to: directory.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        wait(for: [changed], timeout: 8)
        XCTAssertFalse(paths.contains { $0.hasSuffix(".txt") }, "Only Swift files count")
    }

    func testRefreshingFromSourcesUpdatesTheOpenMap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-refresh-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Demo")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "func a() { b() }\nfunc b() {}".write(to: directory.appendingPathComponent("Chain.swift"), atomically: true, encoding: .utf8)
        let map = try ProjectMapGenerator.generateSwiftDirectory(directory)
        let controller = try makeController(map)
        try controller.showDocument(StudioMapDocument.generated(map))
        controller.setNodeType("function", hidden: false)

        try "func a() { b() }\nfunc b() { c() }\nfunc c() {}".write(to: directory.appendingPathComponent("Chain.swift"),
                                                                     atomically: true, encoding: .utf8)
        let result = try await controller.refreshFromSources()
        XCTAssertEqual(result.parsed, 1)
        XCTAssertTrue(controller.document?.map.nodes.contains { $0.name == "c" } == true)
        XCTAssertTrue(controller.canvas.nodes.contains { $0.title == "c" })
        XCTAssertFalse(controller.hiddenNodeTypes.contains("function"), "Filters survive a refresh")

        try "func a( {".write(to: directory.appendingPathComponent("Chain.swift"), atomically: true, encoding: .utf8)
        do {
            _ = try await controller.refreshFromSources()
            XCTFail("A syntax error keeps the last good map")
        } catch {
            XCTAssertTrue(controller.document?.map.nodes.contains { $0.name == "c" } == true)
        }
    }
}
