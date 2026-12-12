import XCTest
@testable import GraphViewStudio

/// How precise call resolution is on real code: call links, how many stay ambiguous, and which call sites cause it.
/// Skipped unless `GVS_CALL_REPORT` names a file to write the report to:
///
///     GVS_CALL_REPORT=/tmp/calls.txt swift test --filter CallResolutionReportTests
///
/// It reports on the SwiftAttributeGraph sources, on this package's own sources and on synthetic overload-heavy
/// sources, and lists every call site that stays ambiguous.
@MainActor
final class CallResolutionReportTests: XCTestCase {
    func testCallResolutionReport() throws {
        guard let output = ProcessInfo.processInfo.environment["GVS_CALL_REPORT"] else {
            throw XCTSkip("Set GVS_CALL_REPORT to a file path to run")
        }
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let engine = here.appendingPathComponent("../../../../AttributeGraph/Sources/SwiftAttributeGraph").standardizedFileURL
        let studio = here.appendingPathComponent("../../Sources/GraphViewStudio").standardizedFileURL
        try report("SwiftAttributeGraph", SwiftCodeGraphSource.readSources(in: engine, project: "SwiftAttributeGraph"))
        try report("GraphViewStudio", SwiftCodeGraphSource.readSources(in: studio, project: "GraphViewStudio"))
        try report("Synthetic", Self.syntheticSources(types: 60))
        try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }

    /// Syntactic calls against the compiler's on SwiftAttributeGraph: how many links each makes, how many stay
    /// ambiguous, which links the compiler removes or adds, the known problem cases one by one, and what the compiler
    /// step costs on a cold build and on a warm one. Needs `GVS_CALL_REPORT` and `GVS_INDEX_TESTS=1`; writes
    /// `<GVS_CALL_REPORT>.compiler.txt`. Builds go to `GVS_INDEX_SCRATCH` (or the temporary folder).
    func testCompilerVerifiedCallReport() throws {
        guard let output = ProcessInfo.processInfo.environment["GVS_CALL_REPORT"],
              ProcessInfo.processInfo.environment["GVS_INDEX_TESTS"] == "1" else {
            throw XCTSkip("Set GVS_CALL_REPORT to a file path and GVS_INDEX_TESTS=1 to run")
        }
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let engine = here.appendingPathComponent("../../../../AttributeGraph/Sources/SwiftAttributeGraph").standardizedFileURL
        let scratch = CompilerIndexIntegrationTests.scratch.appendingPathComponent("report-\(UUID().uuidString)")
        let provider = IndexStoreCallIndexProvider(scratchRoot: scratch)

        var start = Date()
        let syntax = try ProjectMapGenerator.analyzeSwiftDirectory(engine)
        let syntaxSeconds = Date().timeIntervalSince(start)
        start = Date()
        let cold = try ProjectMapGenerator.analyzeSwiftDirectory(engine, callIndex: provider)
        let coldSeconds = Date().timeIntervalSince(start)
        start = Date()
        let warm = try ProjectMapGenerator.analyzeSwiftDirectory(engine, callIndex: provider)
        let warmSeconds = Date().timeIntervalSince(start)
        XCTAssertEqual(cold.callResolution?.source, .compiler, cold.callResolution?.summary ?? "")
        XCTAssertEqual(warm.document, cold.document, "A warm run finds the same calls")
        print(String(format: "COMPILER time: syntax only %.2f s; with the compiler, cold %.2f s, warm %.2f s",
                     syntaxSeconds, coldSeconds, warmSeconds))
        print("COMPILER source: \(cold.callResolution?.summary ?? "none")")

        // Qualified names by node id, as the generator makes ids.
        var names: [String: String] = [:]
        for (path, source) in try SwiftCodeGraphSource.readSources(in: engine, project: "SwiftAttributeGraph") {
            for declaration in try SwiftDeclarationScanner.scan(source: source, path: path) {
                let base = "\(declaration.kind == .function ? "function" : declaration.kind.rawValue):\(path):\(declaration.line):\(declaration.column)"
                let id = declaration.kind == .property || declaration.kind == .case ? "\(base):\(declaration.name)" : base
                names[id] = "\(declaration.qualifiedName) (\(URL(fileURLWithPath: path).lastPathComponent):\(declaration.line))"
            }
        }
        func calls(_ document: GraphDocument) -> [String: String] {
            var result: [String: String] = [:]
            for link in document.links where link.type == GraphBuiltins.calls.id {
                result["\(link.from)\u{0}\(link.to)"] = link.label ?? GraphBuiltins.callLabel
            }
            return result
        }
        func describe(_ key: String) -> String {
            let ends = key.split(separator: "\u{0}").map(String.init)
            return "\(names[ends[0]] ?? ends[0]) → \(names[ends[1]] ?? ends[1])"
        }
        let before = calls(syntax.document), after = calls(cold.document)
        for (title, links) in [("SYNTAX", before), ("COMPILER", after)] {
            let ambiguous = links.values.filter { $0 == GraphBuiltins.callLabel }.count
            print(String(format: "\(title): %d call links, %d possible (%.1f %%)", links.count, ambiguous,
                         links.isEmpty ? 0 : Double(ambiguous) / Double(links.count) * 100))
        }
        let removed = before.keys.filter { after[$0] == nil }.sorted()
        let added = after.keys.filter { before[$0] == nil }.sorted()
        let confirmed = before.keys.filter { after[$0] != nil }
        print("COMPILER: \(confirmed.count) syntactic links confirmed (\(confirmed.filter { before[$0] == GraphBuiltins.callLabel }.count) of them possible calls), \(removed.count) removed (\(removed.filter { before[$0] == GraphBuiltins.callLabel }.count) possible, \(removed.filter { before[$0] != GraphBuiltins.callLabel }.count) certain), \(added.count) added")
        func target(_ key: String) -> String {
            let id = String(key.split(separator: "\u{0}")[1])
            return (names[id] ?? id).components(separatedBy: " (").first ?? id
        }
        for (title, keys) in [("removed", removed), ("added", added)] {
            var byTarget: [String: Int] = [:]
            for key in keys { byTarget[target(key), default: 0] += 1 }
            print("COMPILER \(title) by target: \(byTarget.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(40))")
        }
        for key in removed where before[key] != GraphBuiltins.callLabel { print("COMPILER removed certain: \(describe(key))") }
        for key in added { print("COMPILER added: \(describe(key)) [\(after[key]!)]") }
        // The cases the syntax could not settle.
        for name in ["valueImpl", "addInput", "breadthFirstSearch", "description", "OptionalAttribute.init", "destroyBody",
                     "map", "toDict", "_update", "_destroySelf"] {
            func matching(_ links: [String: String]) -> [String] {
                links.keys.filter { key in
                    let qualified = target(key)
                    return name.contains(".") ? qualified.hasPrefix(name) : qualified.split(separator: ".").last?.hasPrefix(name + "(") == true
                }.sorted()
            }
            let old = matching(before), new = matching(after)
            print("CASE \(name): syntax \(old.count) links (\(old.filter { before[$0] == GraphBuiltins.callLabel }.count) possible), compiler \(new.count) links")
            for key in old where after[key] == nil { print("CASE \(name)   gone: \(describe(key)) [\(before[key]!)]") }
            for key in new where before[key] == nil { print("CASE \(name)   new: \(describe(key))") }
        }
        try lines.joined(separator: "\n").write(toFile: output + ".compiler.txt", atomically: true, encoding: .utf8)
    }

    private var lines: [String] = []

    private static func describe(_ base: SwiftCall.Base) -> String {
        switch base {
        case .none: "nothing"
        case .selfValue: "self"
        case .superValue: "super"
        case let .type(name): "type \(name)"
        case let .path(parts): parts.joined(separator: ".")
        case let .value(name): "a \(name) literal"
        case let .call(inner): "\(inner.name)(…)"
        case .expression: "an expression"
        }
    }
    private func print(_ line: String) { lines.append(line) }

    /// Types with overloaded members and callers that reach them through every kind of receiver.
    static func syntheticSources(types: Int) -> [String: String] {
        var sources: [String: String] = [:]
        for index in 0..<types {
            let name = "Store\(index)"
            let other = "Store\((index + 1) % types)"
            sources["Sources/Synthetic/Group\(index % 6)/\(name).swift"] = """
            final class \(name) {
                var next: \(other)?
                init() {}
                init(capacity: Int) {}
                static func make() -> \(name) { \(name)() }
                func load() {}
                func load(_ id: Int) {}
                func load(from path: String) {}
                func load(from path: String, options: Int = 0) {}
                func update(_ body: () -> Void) {}
                func update(animated: Bool, _ body: () -> Void) {}
                func refresh() {
                    load(); load(1); self.load(from: "a"); load(from: "a", options: 1)
                    update { }; update(animated: true) { }
                    next?.load(2)
                    let local = \(other)(capacity: 3)
                    local.load()
                    \(name).make().load()
                    [1, 2].forEach { load($0) }
                }
            }
            """
        }
        return sources
    }

    private func report(_ name: String, _ sources: [String: String]) throws {
        var files: [[SwiftDeclaration]] = []
        for path in sources.keys.sorted() { files.append(try SwiftDeclarationScanner.scan(source: sources[path]!, path: path)) }
        let resolver = SwiftCallResolver(files: files)
        var sites = 0, unique = 0, none = 0, ambiguous = 0
        var ambiguousByBase: [String: Int] = [:]
        var ambiguousByName: [String: Int] = [:]
        var examples: [String] = []
        var dropped: [String] = []
        var sitesList: [String] = []
        for (index, declaration) in resolver.declarations.enumerated() {
            for call in declaration.callSites {
                sites += 1
                let targets = resolver.resolve(call, from: index)
                sitesList.append("\(declaration.path):\(call.line):\(call.column) \(call.name) on \(Self.describe(call.base)) → "
                                 + targets.map { resolver.declarations[$0].qualifiedName }.joined(separator: " | "))
                switch targets.count {
                case 0:
                    none += 1
                    // A same-named member function the labels fit: a call left out on purpose (a receiver from
                    // outside the project, a static member called on a value) or a missed one; listed to check.
                    let named = resolver.declarations.filter {
                        $0.kind == .function && $0.container != nil && !$0.isLocal && $0.baseName == call.name
                            && SwiftCallResolver.accepts($0.parameters, labels: call.labels)
                    }
                    if !named.isEmpty, call.base != .none {
                        dropped.append("\(declaration.path):\(call.line) \(call.name) on \(Self.describe(call.base)) — not \(named.prefix(4).map(\.qualifiedName).joined(separator: " | "))")
                    }
                case _ where resolver.isCertain(targets): unique += 1
                default:
                    ambiguous += 1
                    let base: String = switch call.base {
                    case .none: "none"
                    case .selfValue: "self"
                    case .superValue: "super"
                    case .type: "type"
                    case .path: "path"
                    case .value: "literal"
                    case .call: "call"
                    case .expression: "expression"
                    }
                    ambiguousByBase[base, default: 0] += 1
                    ambiguousByName["\(call.name)(\(call.labels.map { $0 + ":" }.joined()))", default: 0] += 1
                    if examples.count < 400 {
                        examples.append("\(declaration.path):\(call.line) \(base) \(call.name) → "
                                        + targets.prefix(6).map { resolver.declarations[$0].qualifiedName }.sorted().joined(separator: " | ")
                                        + (targets.count > 6 ? " … (\(targets.count))" : ""))
                    }
                }
            }
        }
        let start = Date()
        let document = try SwiftCodeGraphSource.document(sources: sources, project: name)
        let seconds = Date().timeIntervalSince(start)
        let statistics = ProjectGraphDisplay(map: try ProjectMap(document: document)).statistics
        print(String(format: "CALLS \(name): generated in %.2f s", seconds))
        let percent = statistics.callLinks == 0 ? 0 : Double(statistics.ambiguousCallLinks) / Double(statistics.callLinks) * 100
        print("CALLS \(name): \(sources.count) files, \(sites) call sites: \(unique) to one declaration, \(ambiguous) ambiguous, \(none) to none")
        print(String(format: "CALLS \(name): %d call links, %d ambiguous (%.1f %%)", statistics.callLinks, statistics.ambiguousCallLinks, percent))
        print("CALLS \(name): ambiguous sites by receiver: \(ambiguousByBase.sorted { $0.value > $1.value })")
        print("CALLS \(name): ambiguous names: \(ambiguousByName.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(20))")
        for example in examples { print("CALLS \(name) example: \(example)") }
        print("CALLS \(name): \(dropped.count) calls to nothing although a member of that name fits")
        for line in dropped { print("CALLS \(name) nothing: \(line)") }
        for line in sitesList { print("CALLS \(name) site: \(line)") }
    }
}
