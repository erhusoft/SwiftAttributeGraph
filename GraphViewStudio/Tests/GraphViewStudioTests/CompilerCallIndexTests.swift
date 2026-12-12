import AppKit
import XCTest
@testable import GraphViewStudio

/// Calls verified by the compiler: the index's resolved calls replace the syntactic estimate file by file, calls into
/// the standard library make no link, and every way the index can be missing falls back to syntax. These tests use
/// index data written by hand (``CompilerCallIndex``), so they need no build; `CompilerIndexIntegrationTests` builds
/// the same fixture for real.
@MainActor
final class CompilerCallIndexTests: XCTestCase {
    /// Overloads that differ only by argument type, dispatch through a protocol and a superclass, and a standard
    /// library `map` next to a project method named `map`.
    static let fixture: [String: String] = [
        "Store.swift": """
        final class Store {
            func add(_ value: Int) {}
            func add(_ value: String) {}
            func map(_ transform: (Int) -> Int) -> Int { transform(1) }
        }
        """,
        "Shapes.swift": """
        protocol Shape { func area() -> Double }
        struct Circle: Shape { func area() -> Double { 1 } }
        struct Square: Shape { func area() -> Double { 2 } }
        class Base { func draw() {} }
        final class Sub: Base { override func draw() { super.draw() } }
        """,
        "Run.swift": """
        func run(_ store: Store, _ shapes: [any Shape], _ items: [Base], _ values: [Int]) -> Double {
            store.add(1)
            store.add("one")
            items[0].draw()
            _ = values.sorted().map { $0 + 1 }
            return shapes[0].area()
        }
        func useStore(_ store: Store) -> Int { store.map { $0 } }
        """,
    ]

    static var sources: [String: String] {
        Dictionary(uniqueKeysWithValues: fixture.map { ("Sources/Fix/\($0.key)", $0.value) })
    }

    typealias Definition = CompilerCallIndex.Definition

    static func def(_ file: String, _ line: Int, _ column: Int, _ name: String,
                            _ kind: CompilerCallIndex.Kind) -> Definition {
        Definition(path: "Sources/Fix/\(file)", line: line, column: column, name: name, kind: kind)
    }

    static let run = def("Run.swift", 1, 6, "run(_:_:_:_:)", .function)
    static let useStore = def("Run.swift", 8, 6, "useStore(_:)", .function)
    static let addInt = def("Store.swift", 2, 10, "add(_:)", .function)
    static let addString = def("Store.swift", 3, 10, "add(_:)", .function)
    static let storeMap = def("Store.swift", 4, 10, "map(_:)", .function)
    static let shapeArea = def("Shapes.swift", 1, 23, "area()", .function)
    static let baseDraw = def("Shapes.swift", 4, 19, "draw()", .function)
    static let subDraw = def("Shapes.swift", 5, 39, "draw()", .function)

    static func call(_ caller: Definition, _ target: CompilerCallIndex.Target, line: Int) -> CompilerCallIndex.Call {
        CompilerCallIndex.Call(caller: caller, target: target, path: caller.path, line: line, column: 5)
    }

    /// What the compiler reports for the fixture (relative paths, as after ``CompilerCallIndex/relativized``).
    static var fakeIndex: CompilerCallIndex {
        CompilerCallIndex(files: Set(fixture.keys.map { "Sources/Fix/\($0)" }), calls: [
            call(run, .project(addInt), line: 2),
            call(run, .project(addString), line: 3),
            call(run, .project(baseDraw), line: 4),
            call(run, .external("sorted"), line: 5),
            call(run, .external("map"), line: 5),
            call(run, .external("+"), line: 5),
            call(run, .project(shapeArea), line: 6),
            call(useStore, .project(storeMap), line: 8),
            call(subDraw, .project(baseDraw), line: 5),
        ])
    }

    private func node(_ document: GraphDocument, _ type: String, _ label: String, line: Int? = nil,
                      file: String? = nil) throws -> GraphNode {
        try XCTUnwrap(document.nodes.first {
            $0.type == type && $0.label == label && (line == nil || $0.source?.line == line)
                && (file == nil || $0.source?.path == "Sources/Fix/\(file!)")
        }, "\(type) \(label) \(line.map(String.init) ?? "")")
    }

    /// Calls out of `caller`, as `target id → label`.
    private func calls(_ document: GraphDocument, from caller: String) -> [String: String] {
        var result: [String: String] = [:]
        for link in document.links where link.from == caller && link.type == GraphBuiltins.calls.id {
            result[link.to] = link.label ?? GraphBuiltins.callLabel
        }
        return result
    }

    // MARK: Mapping

    func testSyntaxAloneLeavesTheKnownProblemCases() throws {
        let document = try SwiftCodeGraphSource.document(sources: Self.sources, project: "Fix")
        let run = try node(document, "function", "run")
        let out = calls(document, from: run.id)
        let addInt = try node(document, "function", "add", line: 2)
        let addString = try node(document, "function", "add", line: 3)
        XCTAssertEqual(out[addInt.id], "possible call", "Overloads that differ only by type stay ambiguous")
        XCTAssertEqual(out[addString.id], "possible call")
        XCTAssertNotNil(out[try node(document, "function", "map").id], "The standard library's map links to Store.map")
        XCTAssertEqual(out[try node(document, "function", "draw", line: 5).id], "possible call", "Sub.draw is a guess")
    }

    func testTheCompilersCallsReplaceTheSyntacticOnes() throws {
        var cache = SwiftScanCache()
        let mapped = try SwiftCodeGraphSource.mappedDocument(sources: Self.sources, project: "Fix", cache: &cache,
                                                             calls: Self.fakeIndex)
        let document = mapped.document
        XCTAssertEqual(mapped.fallbackFiles, [])
        let run = try node(document, "function", "run")
        let expected: [String: String] = try [
            node(document, "function", "add", line: 2).id: "call",
            node(document, "function", "add", line: 3).id: "call",
            node(document, "function", "draw", line: 4).id: "call",
            node(document, "function", "area", line: 1).id: "call",
        ]
        XCTAssertEqual(calls(document, from: run.id), expected, "Each call has exactly the compiler's target")
        XCTAssertEqual(run.properties["unresolvedCalls"], ["map", "sorted"],
                       "Calls into the standard library make no link; operators are not listed")
        let useStore = try node(document, "function", "useStore")
        XCTAssertEqual(calls(document, from: useStore.id), [try node(document, "function", "map").id: "call"])
        let subDraw = try node(document, "function", "draw", line: 5)
        XCTAssertEqual(calls(document, from: subDraw.id), [try node(document, "function", "draw", line: 4).id: "call"])
        XCTAssertFalse(document.links.contains { ($0.label ?? "possible call") == "possible call" && $0.type == "calls" },
                       "Nothing stays ambiguous")
        // Everything else is the syntactic map's: same nodes, same containment and conformance links.
        let syntactic = try SwiftCodeGraphSource.document(sources: Self.sources, project: "Fix")
        XCTAssertEqual(document.nodes.map(\.id), syntactic.nodes.map(\.id))
        XCTAssertEqual(document.links.filter { $0.type != "calls" }, syntactic.links.filter { $0.type != "calls" })
    }

    func testAnImplicitInitializerLinksToItsTypeAndCallsFromPropertiesAreLeftOut() throws {
        let sources = ["Sources/Fix/Point.swift": """
        struct Point { var x: Int }
        var origin: Point { make() }
        func make() -> Point { Point(x: 0) }
        """]
        let point = Self.def("Point.swift", 1, 8, "Point", .type)
        let make = Self.def("Point.swift", 3, 6, "make()", .function)
        let origin = Self.def("Point.swift", 2, 5, "origin", .property)
        let index = CompilerCallIndex(files: ["Sources/Fix/Point.swift"], calls: [
            Self.call(make, .project(point), line: 3),
            Self.call(origin, .project(make), line: 2),
        ])
        var cache = SwiftScanCache()
        let document = try SwiftCodeGraphSource.mappedDocument(sources: sources, project: "Fix", cache: &cache,
                                                               calls: index).document
        let makeNode = try node(document, "function", "make")
        XCTAssertEqual(calls(document, from: makeNode.id), [try node(document, "struct", "Point").id: "call"])
        XCTAssertFalse(document.links.contains { $0.type == "calls" && $0.from.hasPrefix("property:") },
                       "Like the syntactic map, properties make no calls")
    }

    func testCodeInAnotherPlatformsBranchKeepsItsCalls() throws {
        let sources = ["Sources/Fix/Lock.swift": """
        #if os(Windows)
        func lock() { helperA() }
        #else
        func lock() { helperB() }
        #endif
        func helperA() {}
        func helperB() {}
        func use() { lock() }
        """]
        let active = Self.def("Lock.swift", 4, 6, "lock()", .function)
        let helperB = Self.def("Lock.swift", 7, 6, "helperB()", .function)
        let use = Self.def("Lock.swift", 8, 6, "use()", .function)
        let index = CompilerCallIndex(
            files: ["Sources/Fix/Lock.swift"],
            calls: [Self.call(active, .project(helperB), line: 4), Self.call(use, .project(active), line: 8)],
            definitions: [active, Self.def("Lock.swift", 6, 6, "helperA()", .function), helperB, use])
        var cache = SwiftScanCache()
        let document = try SwiftCodeGraphSource.mappedDocument(sources: sources, project: "Fix", cache: &cache, calls: index).document
        let windows = try node(document, "function", "lock", line: 2)
        let other = try node(document, "function", "lock", line: 4)
        XCTAssertEqual(calls(document, from: try node(document, "function", "use").id), [windows.id: "call", other.id: "call"],
                       "The compiler's target and its twin in the other branch, as the syntactic map links them")
        XCTAssertEqual(calls(document, from: windows.id), [try node(document, "function", "helperA").id: "call"],
                       "A branch the compiler did not build keeps its syntactic calls")
        XCTAssertEqual(calls(document, from: other.id), [try node(document, "function", "helperB").id: "call"])
    }

    func testFilesTheIndexDoesNotCoverKeepTheSyntacticCalls() throws {
        var index = Self.fakeIndex
        index.files.remove("Sources/Fix/Run.swift")
        var cache = SwiftScanCache()
        let mapped = try SwiftCodeGraphSource.mappedDocument(sources: Self.sources, project: "Fix", cache: &cache, calls: index)
        XCTAssertEqual(mapped.fallbackFiles, ["Sources/Fix/Run.swift"])
        let syntactic = try SwiftCodeGraphSource.document(sources: Self.sources, project: "Fix")
        let run = try node(mapped.document, "function", "run")
        XCTAssertEqual(calls(mapped.document, from: run.id), calls(syntactic, from: run.id))
        let subDraw = try node(mapped.document, "function", "draw", line: 5)
        XCTAssertEqual(calls(mapped.document, from: subDraw.id), [try node(mapped.document, "function", "draw", line: 4).id: "call"])
    }

    func testACallerTheScannerCannotPlaceSendsItsFileBackToSyntax() throws {
        var index = Self.fakeIndex
        index.calls.append(Self.call(Self.def("Run.swift", 7, 3, "ghost()", .function), .project(Self.addInt), line: 7))
        var cache = SwiftScanCache()
        let mapped = try SwiftCodeGraphSource.mappedDocument(sources: Self.sources, project: "Fix", cache: &cache, calls: index)
        XCTAssertEqual(mapped.fallbackFiles, ["Sources/Fix/Run.swift"])
    }

    func testAbsolutePathsBecomeMapPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-index-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Fix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The index writes real paths: `/private/var/…` for a folder reached as `/var/…`.
        let real = CompilerCallIndex.canonicalPath(directory.path)
        let inside = Definition(path: real + "/Run.swift", line: 1, column: 6, name: "run()", kind: .function)
        let outside = Definition(path: "/elsewhere/Other.swift", line: 3, column: 6, name: "helper(_:)", kind: .function)
        let index = CompilerCallIndex(files: [real + "/Run.swift", "/elsewhere/Other.swift"], calls: [
            CompilerCallIndex.Call(caller: inside, target: .project(outside), path: inside.path, line: 2, column: 5),
            CompilerCallIndex.Call(caller: outside, target: .project(inside), path: outside.path, line: 4, column: 5),
        ])
        let relative = index.relativized(toSourceDirectory: directory.path, project: "Fix")
        XCTAssertEqual(relative.files, ["Sources/Fix/Run.swift"])
        XCTAssertEqual(relative.calls.count, 1, "Calls made outside the folder are not the map's")
        XCTAssertEqual(relative.calls.first?.caller.path, "Sources/Fix/Run.swift")
        XCTAssertEqual(relative.calls.first?.target, .external("helper"), "A target outside the folder is external")
    }

    // MARK: Analysis and fallback

    private struct FakeProvider: CallIndexProvider {
        var result: Result<CompilerCallIndex, Error>
        func callIndex(for request: CallIndexRequest) throws -> CompilerCallIndex { try result.get() }
    }

    private func writeFixture() throws -> (root: URL, directory: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-index-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Fix")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, source) in Self.fixture {
            try source.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        return (root, directory)
    }

    /// The hand-written index with absolute paths below `directory`, as a provider returns it.
    private func absoluteIndex(in directory: URL) -> CompilerCallIndex {
        let real = CompilerCallIndex.canonicalPath(directory.path)
        func absolute(_ definition: Definition) -> Definition {
            var copy = definition
            copy.path = real + "/" + definition.path.dropFirst("Sources/Fix/".count)
            return copy
        }
        let fake = Self.fakeIndex
        return CompilerCallIndex(files: Set(fake.files.map { real + "/" + $0.dropFirst("Sources/Fix/".count) }), calls: fake.calls.map { call in
            var copy = call
            copy.caller = absolute(call.caller)
            copy.path = copy.caller.path
            if case let .project(target) = call.target { copy.target = .project(absolute(target)) }
            return copy
        })
    }

    func testAnalysisUsesTheCompilerAndKeepsTheSyntacticMapAsAnAlternative() throws {
        let fixture = try writeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let provider = FakeProvider(result: .success(absoluteIndex(in: fixture.directory)))
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory, callIndex: provider)
        XCTAssertEqual(analysis.callResolution, CallResolution(source: .compiler))
        XCTAssertEqual(analysis.callResolution?.title, "Verified by compiler")
        XCTAssertFalse(analysis.relations.contains { $0.id == MapSelection.possibleCalls })
        let syntactic = try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory)
        XCTAssertNil(syntactic.callResolution, "Without a provider the analysis is the one it always was")
        let alternative = analysis.withSyntacticCalls()
        XCTAssertEqual(alternative.document, syntactic.document)
        XCTAssertEqual(alternative.callResolution, CallResolution(source: .syntax, note: "compiler verification turned off"))

        let map = try ProjectMapGenerator.map(from: analysis, selection: .everything)
        XCTAssertEqual(map.callResolution, CallResolution(source: .compiler), "The map records where its calls come from")
        XCTAssertNil(try ProjectMapGenerator.map(from: syntactic, selection: .everything).callResolution)
    }

    func testAnUnavailableIndexFallsBackToSyntaxAndSaysWhy() throws {
        let fixture = try writeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let syntactic = try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory)
        for (error, note) in [
            (CallIndexUnavailable("the build failed") as Error, "the build failed"),
            (CancellationError() as Error, "the compiler step was skipped"),
            (CocoaError(.fileReadNoPermission) as Error, "the index could not be read"),
        ] {
            let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory,
                                                                         callIndex: FakeProvider(result: .failure(error)))
            XCTAssertEqual(analysis.document, syntactic.document)
            XCTAssertEqual(analysis.callResolution, CallResolution(source: .syntax, note: note))
            XCTAssertEqual(analysis.callResolution?.summary, "Estimated from syntax (\(note))")
            XCTAssertEqual(analysis.withSyntacticCalls().document, syntactic.document)
        }
    }

    func testPartlyCoveredProjectsSayHowManyFilesWereEstimated() throws {
        let fixture = try writeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        var index = absoluteIndex(in: fixture.directory)
        index.files = index.files.filter { !$0.hasSuffix("/Run.swift") }
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory, callIndex: FakeProvider(result: .success(index)))
        XCTAssertEqual(analysis.callResolution, CallResolution(source: .compiler, note: "1 file estimated from syntax"))
    }

    // MARK: Saved maps

    func testTheCallSourceRoundTripsAndOldMapsDecodeUnchanged() throws {
        let analysis = try ProjectAnalysis.analyze(sources: Self.sources, project: "Fix")
        var map = try ProjectMapGenerator.map(from: analysis, selection: .everything)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = try XCTUnwrap(String(data: encoder.encode(map), encoding: .utf8))
        XCTAssertFalse(plain.contains("callResolution"), "Maps without a recorded source are written as before")
        map.callResolution = CallResolution(source: .syntax, note: "the build failed")
        let data = try encoder.encode(map)
        XCTAssertTrue(try XCTUnwrap(String(data: data, encoding: .utf8))
            .contains(#""callResolution":{"note":"the build failed","source":"syntax"}"#))
        XCTAssertEqual(try JSONDecoder().decode(ProjectMap.self, from: data), map)
        let legacy = #"{"version":1,"project":"Old","nodes":[{"id":"f","kind":"file","name":"A.swift","path":"A.swift","inputs":[],"unresolvedCalls":[]}],"edges":[]}"#
        let old = try JSONDecoder().decode(ProjectMap.self, from: Data(legacy.utf8))
        XCTAssertNil(old.callResolution)
        XCTAssertEqual(old, ProjectMap(version: 1, project: "Old", nodes: [
            ProjectMap.Node(id: "f", kind: .file, name: "A.swift", path: "A.swift", line: nil, documentation: nil, inputs: [],
                            output: nil, unresolvedCalls: []),
        ], edges: []))
    }

    func testTheStatusCaptionSaysWhereCallsComeFrom() throws {
        var map = try ProjectMapGenerator.map(from: ProjectAnalysis.analyze(sources: Self.sources, project: "Fix"), selection: .everything)
        XCTAssertFalse(ProjectGraphDisplay(map: map).statistics.caption.contains("syntax"))
        map.callResolution = CallResolution(source: .compiler)
        XCTAssertTrue(ProjectGraphDisplay(map: map).statistics.caption.hasSuffix("ambiguous (verified by compiler)"))
        map.callResolution = CallResolution(source: .syntax, note: "the build failed")
        XCTAssertTrue(ProjectGraphDisplay(map: map).statistics.caption.hasSuffix("ambiguous (estimated from syntax)"))
    }

    // MARK: Dialog and preference

    func testTheSelectionFormShowsTheCallSourceAndCanTurnTheCompilerOff() throws {
        let fixture = try writeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(
            fixture.directory, callIndex: FakeProvider(result: .success(absoluteIndex(in: fixture.directory))))
        let form = MapSelectionForm(analysis: analysis, selection: .everything, verifiesCalls: true)
        XCTAssertEqual(form.callSourceLabel.stringValue, "Calls: Verified by compiler")
        XCTAssertEqual(form.compilerCheckbox.state, .on)
        XCTAssertNil(form.relationCheckbox(MapSelection.possibleCalls))
        var turnedOn: [Bool] = []
        form.onVerifyCallsChange = { turnedOn.append($0) }
        form.compilerCheckbox.performClick(nil)
        XCTAssertEqual(turnedOn, [false])
        XCTAssertEqual(form.analysis.callResolution?.source, .syntax, "Unchecked, the dialog shows the syntactic map")
        XCTAssertEqual(form.callSourceLabel.stringValue, "Calls: Estimated from syntax (compiler verification turned off)")
        let totals = form.analysis.totals(for: .everything)
        XCTAssertEqual(form.totalsLabel.stringValue, "\(totals.nodes) nodes • \(totals.links) links")
        XCTAssertNotNil(form.relationCheckbox(MapSelection.possibleCalls))
        form.compilerCheckbox.performClick(nil)
        XCTAssertEqual(turnedOn, [false, true])
        XCTAssertEqual(form.analysis.callResolution?.source, .compiler)

        // Checking the box when the compiler was not asked only takes effect at the next analysis.
        let plain = MapSelectionForm(analysis: try ProjectMapGenerator.analyzeSwiftDirectory(fixture.directory),
                                     selection: .everything, verifiesCalls: false)
        XCTAssertEqual(plain.callSourceLabel.stringValue, "Calls: Estimated from syntax")
        plain.compilerCheckbox.performClick(nil)
        XCTAssertEqual(plain.callSourceLabel.stringValue, "Calls: Estimated from syntax (the compiler is used from the next analysis)")
    }

    func testCompilerVerificationIsOnByDefaultAndCanBeTurnedOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CompilerCallIndexTests-\(UUID().uuidString)"))
        XCTAssertTrue(CallVerificationPreference.isEnabled(in: defaults))
        CallVerificationPreference.setEnabled(false, in: defaults)
        XCTAssertFalse(CallVerificationPreference.isEnabled(in: defaults))
    }

    func testRefreshingUsesTheCompilerOnlyWhenTheUserWantsIt() async throws {
        let fixture = try writeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let map = try ProjectMapGenerator.generateSwiftDirectory(fixture.directory)
        let controller = GraphStudioViewController()
        controller.preferences = try XCTUnwrap(UserDefaults(suiteName: "CompilerCallIndexTests-\(UUID().uuidString)"))
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        controller.callIndexProvider = FakeProvider(result: .success(absoluteIndex(in: fixture.directory)))
        try controller.showDocument(StudioMapDocument.generated(map))
        _ = try await controller.refreshFromSources()
        XCTAssertEqual(controller.document?.map.callResolution, CallResolution(source: .compiler))
        XCTAssertFalse(controller.document?.map.edges.contains { $0.kind == .candidateCall && $0.label == nil } ?? true)

        CallVerificationPreference.setEnabled(false, in: controller.preferences)
        controller.callIndexProvider = FakeProvider(result: .failure(CallIndexUnavailable("must not be asked")))
        _ = try await controller.refreshFromSources()
        XCTAssertNil(controller.document?.map.callResolution)
        XCTAssertTrue(controller.document?.map.edges.contains { $0.kind == .candidateCall && $0.label == nil } ?? false)
    }

    // MARK: Finding the package and the toolchain

    func testThePackageIsTheNearestFolderWithAManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-package-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Fix/Nested")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(SwiftPackageLocator.packageRoot(containing: directory))
        try "// swift-tools-version: 5.9".write(to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        XCTAssertEqual(SwiftPackageLocator.packageRoot(containing: directory)?.standardizedFileURL.path, root.standardizedFileURL.path)
    }

    func testTheIndexStoreLibraryComesFromTheActiveToolchain() throws {
        let developer = "/Fake/Xcode.app/Contents/Developer"
        let bundled = developer + "/Toolchains/XcodeDefault.xctoolchain/usr"
        var locator = ToolchainLocator(environment: ["DEVELOPER_DIR": developer], fileExists: { $0.hasPrefix(bundled) },
                                       findSwift: { nil })
        XCTAssertEqual(try locator.locate(), Toolchain(swift: bundled + "/bin/swift", indexStoreLibrary: bundled + "/lib/libIndexStore.dylib"))

        locator = ToolchainLocator(environment: [:], fileExists: { $0.hasPrefix("/Other/usr") },
                                   findSwift: { "/Other/usr/bin/swift" })
        XCTAssertEqual(try locator.locate(), Toolchain(swift: "/Other/usr/bin/swift", indexStoreLibrary: "/Other/usr/lib/libIndexStore.dylib"))

        locator = ToolchainLocator(environment: [:], fileExists: { $0 == "/Other/usr/bin/swift" }, findSwift: { "/Other/usr/bin/swift" })
        XCTAssertThrowsError(try locator.locate()) { error in
            XCTAssertEqual((error as? CallIndexUnavailable)?.reason, "libIndexStore.dylib was not found in the active toolchain")
        }
        locator = ToolchainLocator(environment: [:], fileExists: { _ in false }, findSwift: { nil })
        XCTAssertThrowsError(try locator.locate()) { error in
            XCTAssertEqual((error as? CallIndexUnavailable)?.reason, "no Swift toolchain was found")
        }
    }

    func testTheProviderSaysWhyItCannotHelpWithoutBuilding() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try "func a() {}".write(to: directory.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        let provider = IndexStoreCallIndexProvider(
            scratchRoot: directory.appendingPathComponent("scratch"),
            toolchain: ToolchainLocator(environment: [:], fileExists: { _ in false }, findSwift: { nil }))
        XCTAssertThrowsError(try provider.callIndex(for: CallIndexRequest(sourceDirectory: directory))) { error in
            XCTAssertEqual((error as? CallIndexUnavailable)?.reason, "the folder is not inside a Swift package")
        }
    }

    // MARK: Running the build

    func testABuildThatTakesTooLongIsStopped() throws {
        let start = Date()
        XCTAssertThrowsError(try BuildProcess.run(executable: "/bin/sleep", arguments: ["20"], log: nil, timeout: 0.3,
                                                  isCancelled: { false })) { error in
            XCTAssertEqual(error as? BuildProcess.Failure, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testACancelledBuildIsStopped() throws {
        let start = Date()
        XCTAssertThrowsError(try BuildProcess.run(executable: "/bin/sleep", arguments: ["20"], log: nil, timeout: 60,
                                                  isCancelled: { Date().timeIntervalSince(start) > 0.2 })) { error in
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(try BuildProcess.run(executable: "/usr/bin/true", arguments: [], log: nil, timeout: 10, isCancelled: { false }), 0)
        XCTAssertEqual(try BuildProcess.run(executable: "/usr/bin/false", arguments: [], log: nil, timeout: 10, isCancelled: { false }), 1)
    }
}
