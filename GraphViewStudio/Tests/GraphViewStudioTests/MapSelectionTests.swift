import AppKit
import XCTest
@testable import GraphViewStudio

/// Analyze first, then choose: the generator reads the whole project once into a ``ProjectAnalysis``, the user picks
/// what to leave out with a ``MapSelection``, and only then the map is built. Changing the selection re-filters the
/// analysis and never parses again.
@MainActor
final class MapSelectionTests: XCTestCase {
    private let sources = [
        "Sources/Demo/Main.swift": """
        func main() { let point = Point(x: 1); _ = point.moved(by: 2); Canvas().draw(point) }
        """,
        "Sources/Demo/Model/Point.swift": """
        protocol Shape { func area() -> Double }
        struct Point: Shape, Equatable {
            var x: Int
            init(x: Int) { self.x = x; normalize() }
            func area() -> Double { 0 }
            func moved(by delta: Int) -> Point { helper(); return Point(x: x + delta) }
        }
        func normalize() {}
        """,
        "Sources/Demo/Model/Point+Helpers.swift": """
        extension Point { func helper() { normalize() } }
        """,
        "Sources/Demo/UI/Canvas.swift": """
        class View {}
        final class Canvas: View {
            func draw(_ point: Point) { _ = point.area(); render() }
            func render() {}
        }
        enum Mode { case light, dark }
        func total(_ shapes: [Shape]) -> Double { shapes[0].area() }
        """,
    ]

    private func analysis() throws -> ProjectAnalysis {
        try ProjectAnalysis.analyze(sources: sources, project: "Demo")
    }

    private func id(_ document: GraphDocument, _ type: String, _ label: String) throws -> String {
        try XCTUnwrap(document.nodes.first { $0.type == type && $0.label == label }, "\(type) \(label)").id
    }

    private func assertNoDanglingLinks(_ document: GraphDocument, file: StaticString = #filePath, line: UInt = #line) {
        let ids = Set(document.nodes.map(\.id))
        XCTAssertTrue(document.links.allSatisfy { ids.contains($0.from) && ids.contains($0.to) }, file: file, line: line)
        XCTAssertNoThrow(try document.validate(), file: file, line: line)
    }

    // MARK: Analysis

    func testAnalysisCountsKindsModulesAndRelationsOfTheWholeProject() throws {
        let analysis = try analysis()
        XCTAssertEqual(analysis.document, try SwiftCodeGraphSource.document(sources: sources, project: "Demo"),
                       "The analysis holds the full, unfiltered map")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: analysis.kinds.map { ($0.id, $0.count) }), [
            "file": 4, "protocol": 1, "struct": 1, "class": 2, "enum": 1, "extension": 1, "function": 9,
            "initializer": 1, "property": 1, "case": 2, "external": 1,
        ])
        XCTAssertEqual(analysis.kinds.first?.id, "file", "Kinds keep the map's type order")
        XCTAssertEqual(analysis.kinds.first { $0.id == "struct" }?.name, "Struct")
        XCTAssertEqual(analysis.modules.map(\.id), ["Model", "Root", "UI"])
        XCTAssertEqual(analysis.modules.map(\.count), [12, 2, 9], "Files and declarations per top folder")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: analysis.relations.map { ($0.id, $0.count) }), [
            "contains": 19, "calls": 10, "possibleCalls": 2, "extends": 1, "conforms": 2, "inherits": 1,
        ])
        XCTAssertEqual(analysis.relations.first { $0.id == "possibleCalls" }?.name, "Possible calls")
        let everything = analysis.totals(for: .everything)
        XCTAssertEqual(everything.nodes, analysis.document.nodes.count)
        XCTAssertEqual(everything.links, analysis.document.links.count)
    }

    // MARK: Selection

    func testTheDefaultSelectionKeepsTodaysMap() throws {
        let analysis = try analysis()
        XCTAssertTrue(MapSelection.everything.includesEverything)
        XCTAssertEqual(try analysis.document(for: .everything), analysis.document)
        let map = try ProjectMapGenerator.map(from: analysis, selection: .everything)
        XCTAssertEqual(map, try ProjectMapGenerator.generate(sources: sources, project: "Demo"))
        XCTAssertNil(map.selection, "A map of everything stores no selection")
    }

    func testExcludingFilesKeepsCallsAndDropsOnlyTheirContainment() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        selection.setKind("file", included: false)
        let document = try analysis.document(for: selection)
        assertNoDanglingLinks(document)
        XCTAssertFalse(document.nodes.contains { $0.type == "file" })
        let full = analysis.document
        XCTAssertEqual(document.links.filter { $0.type == "calls" }, full.links.filter { $0.type == "calls" },
                       "A call between two functions stays when their files are left out")
        XCTAssertEqual(document.links.filter { $0.type == "contains" }.count, 10, "Only the file → declaration links go")
        XCTAssertTrue(document.links.contains { $0.from == (try? id(full, "struct", "Point")) && $0.type == "contains" },
                      "A type still contains its members")
        XCTAssertFalse(document.nodeTypes.contains { $0.id == "file" }, "Unused types are not declared")
        XCTAssertEqual(analysis.totals(for: selection).nodes, document.nodes.count)
        XCTAssertEqual(analysis.totals(for: selection).links, document.links.count)
    }

    func testExcludingAContainerDropsContainmentThroughItWithoutRepointing() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        selection.setKind("struct", included: false)
        let document = try analysis.document(for: selection)
        assertNoDanglingLinks(document)
        let full = analysis.document
        let members = try ["init(x:)", "x"].map { label in
            try XCTUnwrap(full.nodes.first { $0.label == label }).id
        } + [try XCTUnwrap(full.nodes.first { $0.label == "moved" }).id]
        for member in members {
            XCTAssertTrue(document.nodes.contains { $0.id == member }, "Members of a left-out type stay")
            XCTAssertFalse(document.links.contains { $0.to == member && $0.type == "contains" },
                           "Containment through the left-out type is dropped, not given to the file")
        }
        XCTAssertFalse(document.links.contains { $0.type == "extends" }, "The extension extended the left-out type")
        XCTAssertFalse(document.links.contains { $0.type == "conforms" })
        XCTAssertFalse(document.nodes.contains { $0.type == "external" }, "An external type nothing points at goes")
        XCTAssertTrue(document.links.contains { $0.from == (try? id(full, "function", "main")) && $0.to == members[0] },
                      "Calls between kept declarations stay")
    }

    func testExcludingAModuleDropsItsNodesAndEveryLinkToThem() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        selection.setModule("UI", included: false)
        let document = try analysis.document(for: selection)
        assertNoDanglingLinks(document)
        XCTAssertFalse(document.nodes.contains { $0.source?.path.hasPrefix("Sources/Demo/UI/") == true })
        XCTAssertFalse(document.links.contains { $0.type == "inherits" })
        XCTAssertEqual(document.links.filter { $0.type == "calls" }.count, 6,
                       "main → Canvas, main → draw, draw's two calls and total's two possible calls go")
        XCTAssertTrue(document.nodes.contains { $0.type == "external" }, "Equatable is still conformed to by Point")
    }

    func testExcludingRelationKindsSeparatesCertainAndPossibleCalls() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        selection.setRelation("possibleCalls", included: false)
        var document = try analysis.document(for: selection)
        XCTAssertFalse(document.links.contains { $0.label == GraphBuiltins.callLabel })
        XCTAssertEqual(document.links.filter { $0.type == "calls" }.count, 10)
        selection = .everything
        selection.setRelation("calls", included: false)
        selection.setRelation("contains", included: false)
        document = try analysis.document(for: selection)
        assertNoDanglingLinks(document)
        XCTAssertEqual(document.links.filter { $0.type == "calls" }.count, 2)
        XCTAssertTrue(document.links.allSatisfy { $0.type != "contains" })
        XCTAssertEqual(document.nodes.count, analysis.document.nodes.count, "Leaving out links keeps every node")
    }

    func testSelectingNothingIsAnError() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        for kind in analysis.kinds { selection.setKind(kind.id, included: false) }
        XCTAssertEqual(analysis.totals(for: selection).nodes, 0)
        XCTAssertThrowsError(try analysis.document(for: selection))
    }

    func testRefilteringNeverReadsTheSourcesAgain() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-selection-\(UUID().uuidString)")
        for (path, source) in sources {
            let url = directory.appendingPathComponent(String(path.dropFirst("Sources/Demo/".count)))
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try source.write(to: url, atomically: true, encoding: .utf8)
        }
        let analysis = try ProjectMapGenerator.analyzeSwiftDirectory(directory)
        XCTAssertEqual(analysis.modules.map(\.id), ["Model", "Root", "UI"], "Modules from the paths below the folder")
        XCTAssertEqual(analysis.sourceDirectory, directory.standardizedFileURL.path)
        try FileManager.default.removeItem(at: directory)
        var selection = MapSelection.everything
        let all = try ProjectMapGenerator.map(from: analysis, selection: selection)
        selection.setKind("property", included: false)
        let fewer = try ProjectMapGenerator.map(from: analysis, selection: selection)
        selection.setModule("UI", included: false)
        let fewest = try ProjectMapGenerator.map(from: analysis, selection: selection)
        XCTAssertGreaterThan(all.nodes.count, fewer.nodes.count)
        XCTAssertGreaterThan(fewer.nodes.count, fewest.nodes.count)
        XCTAssertEqual(fewest.selection, selection, "A filtered map remembers its selection")
        XCTAssertEqual(fewest.sourceDirectory, analysis.sourceDirectory)
    }

    func testSelectionIsStoredOnlyWhenItLeavesSomethingOutAndOldMapsStillDecode() throws {
        let analysis = try analysis()
        var selection = MapSelection.everything
        selection.setKind("case", included: false)
        let map = try ProjectMapGenerator.map(from: analysis, selection: selection)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoded = try JSONDecoder().decode(ProjectMap.self, from: encoder.encode(map))
        XCTAssertEqual(decoded.selection, selection)
        let plain = try ProjectMapGenerator.map(from: analysis, selection: .everything)
        let text = try XCTUnwrap(String(data: encoder.encode(plain), encoding: .utf8))
        XCTAssertFalse(text.contains("\"selection\""), "Maps of everything are written as before")
        let legacy = #"{"version":1,"project":"Old","nodes":[{"id":"f","kind":"file","name":"A.swift","path":"A.swift","inputs":[],"unresolvedCalls":[]}],"edges":[]}"#
        XCTAssertNil(try JSONDecoder().decode(ProjectMap.self, from: Data(legacy.utf8)).selection)
    }

    func testTheLastSelectionIsRememberedPerProject() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MapSelectionTests-\(UUID().uuidString)"))
        let store = MapSelectionStore(preferences: defaults)
        XCTAssertEqual(store.selection(forProjectAt: "/a"), .everything)
        var selection = MapSelection.everything
        selection.setModule("UI", included: false)
        store.remember(selection, forProjectAt: "/a")
        XCTAssertEqual(store.selection(forProjectAt: "/a"), selection)
        XCTAssertEqual(store.selection(forProjectAt: "/b"), .everything)
    }

    // MARK: Dialog

    func testTheSelectionFormShowsCountsAndUpdatesTotalsLive() throws {
        let analysis = try analysis()
        let form = MapSelectionForm(analysis: analysis, selection: .everything)
        var changes = 0
        form.onChange = { changes += 1 }
        XCTAssertEqual(form.kindCheckbox("function")?.title, "Function (9)")
        XCTAssertEqual(form.moduleCheckbox("UI")?.title, "UI (9)")
        XCTAssertEqual(form.relationCheckbox("possibleCalls")?.title, "Possible calls (2)")
        XCTAssertEqual(form.totalsLabel.stringValue, "\(analysis.document.nodes.count) nodes • \(analysis.document.links.count) links")
        XCTAssertTrue(form.canGenerate)

        let files = try XCTUnwrap(form.kindCheckbox("file"))
        files.performClick(nil)
        XCTAssertEqual(form.selection.excludedKinds, ["file"])
        let expected = analysis.totals(for: form.selection)
        XCTAssertEqual(form.totalsLabel.stringValue, "\(expected.nodes) nodes • \(expected.links) links")
        XCTAssertEqual(expected.nodes, analysis.document.nodes.count - 4)
        try XCTUnwrap(form.moduleCheckbox("UI")).performClick(nil)
        try XCTUnwrap(form.relationCheckbox("calls")).performClick(nil)
        XCTAssertEqual(form.selection.excludedModules, ["UI"])
        XCTAssertEqual(form.selection.excludedRelations, ["calls"])
        XCTAssertEqual(changes, 3)

        form.setAll(included: false)
        XCTAssertFalse(form.canGenerate, "Nothing selected, nothing to generate")
        XCTAssertEqual(form.totalsLabel.stringValue, "0 nodes • 0 links")
        form.setAll(included: true)
        XCTAssertEqual(form.selection, .everything)

        // A remembered selection starts the form unchecked where it left things out.
        var remembered = MapSelection.everything
        remembered.setKind("case", included: false)
        let restored = MapSelectionForm(analysis: analysis, selection: remembered)
        XCTAssertEqual(restored.kindCheckbox("case")?.state, .off)
        XCTAssertEqual(restored.kindCheckbox("function")?.state, .on)
    }

    // MARK: Studio flows

    private func temporaryProject(_ source: String) throws -> (root: URL, directory: URL, file: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gvs-choose-\(UUID().uuidString)")
        let directory = root.appendingPathComponent("Sources/Demo")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Box.swift")
        try source.write(to: file, atomically: true, encoding: .utf8)
        return (root, directory, file)
    }

    func testRegenerationAsksWhatToMapAfterAnalyzingEverything() throws {
        _ = NSApplication.shared
        let project = try temporaryProject("struct Box { var size = 1; func open() {} }")
        defer { try? FileManager.default.removeItem(at: project.root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "MapSelectionTests-\(UUID().uuidString)"))
        let controller = GraphStudioViewController()
        controller.preferences = defaults
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        try controller.showDocument(StudioMapDocument.generated(ProjectMapGenerator.generateSwiftDirectory(project.directory)))
        XCTAssertTrue(controller.document?.map.nodes.contains { $0.type == "property" } == true)

        var offered: (analysis: ProjectAnalysis, initial: MapSelection)?
        controller.chooseMapSelection = { analysis, initial in
            offered = (analysis, initial)
            var selection = initial
            selection.setKind("property", included: false)
            return selection
        }
        let finished = expectation(description: "Regeneration completes")
        controller.onGenerationStateChanged = { generating in if !generating { finished.fulfill() } }
        DispatchQueue.main.async { NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn) }
        controller.regenerateMap()
        wait(for: [finished], timeout: 15)
        XCTAssertEqual(offered?.initial, .everything)
        XCTAssertEqual(offered?.analysis.kinds.first { $0.id == "property" }?.count, 1, "The dialog sees the whole project")
        let map = try XCTUnwrap(controller.document?.map)
        XCTAssertFalse(map.nodes.contains { $0.type == "property" })
        XCTAssertEqual(map.selection?.excludedKinds, ["property"])
        XCTAssertEqual(MapSelectionStore(preferences: defaults).selection(forProjectAt: project.directory.standardizedFileURL.path),
                       map.selection, "The choice is remembered for the project")

        // Regenerating again starts from the map's own choice; cancelling leaves the map as it was.
        controller.chooseMapSelection = { _, initial in
            offered?.initial = initial
            return nil
        }
        let cancelled = expectation(description: "Regeneration cancelled")
        controller.onGenerationStateChanged = { generating in if !generating { cancelled.fulfill() } }
        DispatchQueue.main.async { NSApplication.shared.stopModal(withCode: .alertFirstButtonReturn) }
        controller.regenerateMap()
        wait(for: [cancelled], timeout: 15)
        XCTAssertEqual(offered?.initial, map.selection)
        XCTAssertEqual(controller.document?.map, map)
    }

    func testRefreshingFromSourcesKeepsWhatWasLeftOut() async throws {
        let project = try temporaryProject("struct Box { var size = 1; func open() {} }")
        defer { try? FileManager.default.removeItem(at: project.root) }
        var selection = MapSelection.everything
        selection.setKind("property", included: false)
        let map = try ProjectMapGenerator.generateSwiftDirectory(project.directory, selection: selection)
        let controller = GraphStudioViewController()
        controller.preferences = try XCTUnwrap(UserDefaults(suiteName: "MapSelectionTests-\(UUID().uuidString)"))
        controller.loadViewIfNeeded()
        controller.forceGraph.animates = false
        try controller.showDocument(StudioMapDocument.generated(map))
        try "struct Box { var size = 1; var depth = 2; func open() {}; func close() {} }"
            .write(to: project.file, atomically: true, encoding: .utf8)
        _ = try await controller.refreshFromSources()
        let refreshed = try XCTUnwrap(controller.document?.map)
        XCTAssertTrue(refreshed.nodes.contains { $0.name == "close" })
        XCTAssertFalse(refreshed.nodes.contains { $0.type == "property" }, "A refresh keeps what the user left out")
        XCTAssertEqual(refreshed.selection, selection)
    }
}
