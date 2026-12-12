import XCTest
@testable import GraphViewStudio

/// Fixtures for call resolution. A line marked `// → <calls>` lists, in column order, what each call on that line
/// must resolve to: a qualified declaration name, several joined by ` | ` when the call stays ambiguous (sorted), or
/// `?` when it resolves to nothing in the project. Calls that start at the same column (`a.b().c()`) are listed in
/// the order of their text. With `marksStatic`, a static target reads `static T.f()`. Lines without a marker must hold
/// no call.
@MainActor
final class SwiftCallResolutionTests: XCTestCase {
    private func assertResolutions(_ sources: [String: String], marksStatic: Bool = false,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        var files: [[SwiftDeclaration]] = []
        var expected: [String] = []
        for path in sources.keys.sorted() {
            let source = sources[path]!
            files.append(try SwiftDeclarationScanner.scan(source: source, path: path))
            for (index, text) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                guard let marker = text.range(of: "// → ") else { continue }
                let calls = text[marker.upperBound...].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                expected.append("\(path):\(index + 1) " + calls.joined(separator: "; "))
            }
        }
        let resolver = SwiftCallResolver(files: files)
        let declarations = resolver.declarations
        var sites: [(path: String, line: Int, column: Int, text: String)] = []
        for (index, declaration) in declarations.enumerated() {
            for call in declaration.callSites {
                let targets = resolver.resolve(call, from: index).map { target in
                    (marksStatic && declarations[target].isStatic ? "static " : "") + declarations[target].qualifiedName
                }.sorted()
                sites.append((declaration.path, call.line, call.column, targets.isEmpty ? "?" : targets.joined(separator: " | ")))
            }
        }
        sites.sort { ($0.path, $0.line, $0.column, $0.text) < ($1.path, $1.line, $1.column, $1.text) }
        var found: [String] = []
        for site in sites {
            let key = "\(site.path):\(site.line) "
            if let last = found.last, last.hasPrefix(key) {
                found[found.count - 1] += "; " + site.text
            } else {
                found.append(key + site.text)
            }
        }
        XCTAssertEqual(found, expected, "\nmissing: \(expected.filter { !found.contains($0) })\nextra: \(found.filter { !expected.contains($0) })",
                       file: file, line: line)
    }

    func testScopeReceiverAndLabelsPickTheCallee() throws {
        try assertResolutions(["Shapes.swift": """
        func log(_ message: String) {}
        func log(_ message: String, level: Int) {}
        protocol Shape { func area() -> Double }
        extension Shape {
            func describe() -> String { log("area"); return "\\(area())" }       // → log(_:); Shape.area()
        }
        struct Square: Shape {
            var side = 1.0
            init(side: Double) { self.side = side }
            func area() -> Double { side * side }
            func grow() -> Square { Square(side: side) }                         // → Square.init(side:)
            func twice() -> Double { self.area() + area() }                      // → Square.area(); Square.area()
            func report() { describe(); log("x", level: 1) }                     // → Shape.describe(); log(_:level:)
            static func unit() -> Square { Square.make() }                       // → Square.make()
            static func make() -> Square { Square(side: 1) }                     // → Square.init(side:)
        }
        final class Circle: Shape {
            func area() -> Double { 3 }
            func compare(_ other: Square) -> Bool { other.area() > area() }      // → Square.area(); Circle.area()
            func any(_ shapes: [Shape]) -> Double { shapes[0].area() }           // → Circle.area() | Shape.area() | Square.area()
            func nested() -> Int { func helper() -> Int { 1 }; return helper() } // → Circle.nested().helper()
            func unknown() { print("x") }                                        // → ?
        }
        """])
    }

    func testDefaultsTrailingClosuresMemberwiseInitializersAndOtherFiles() throws {
        try assertResolutions([
            "A.swift": """
            func run(times: Int = 1, _ body: () -> Void) {}
            func run(label: String) {}
            func caller() {
                run { }                                                          // → run(times:_:)
                run(times: 2) { }                                                // → run(times:_:)
                run(label: "x")                                                  // → run(label:)
                let point = Point(x: 1, y: 2)                                    // → Point
                _ = point.moved(by: 1)                                           // → Point.moved(by:)
                _ = Double(3)                                                    // → ?
            }
            """,
            "B.swift": """
            struct Point {
                var x: Int
                var y: Int
                func moved(by delta: Int) -> Point { Point(x: x + delta, y: y) } // → Point
            }
            extension Point {
                init(both value: Int) { self.init(x: value, y: value) }          // → Point
                func shifted() -> Point { moved(by: 1) }                         // → Point.moved(by:)
            }
            """,
        ])
    }

    func testReceiverTypesFromPropertiesParametersAndLocals() throws {
        try assertResolutions(["Store.swift": """
        final class Table { func isLive(_ id: Int) -> Bool { true }; func isLive(index: Int) -> Bool { true } }
        final class Other { func isLive(_ id: Int) -> Bool { false } }
        struct Box<Value> { init(value: Value) {} }
        func log(_ message: String) {}
        struct Store {
            var table: Table
            let other = Other()
            func check(_ id: Int, in owner: Store) -> Bool {
                let local = Other()                                          // → Other
                let typed: Table? = table
                _ = local.isLive(id); _ = typed?.isLive(id)                  // → Other.isLive(_:); Table.isLive(_:)
                _ = other.isLive(id); _ = owner.table.isLive(index: id)      // → Other.isLive(_:); Table.isLive(index:)
                return table.isLive(id) && self.table.isLive(id)             // → Table.isLive(_:); Table.isLive(_:)
            }
            func unknown(_ values: [Table]) -> Bool { values[0].isLive(1) }  // → Other.isLive(_:) | Table.isLive(_:)
            func generic() { _ = Box<Int>(value: 1) }                        // → Box.init(value:)
            func platform() {
                #if os(macOS)
                log("mac")                                                   // → log(_:)
                #endif
            }
        }
        """])
    }

    func testCallSitesRecordTheirShape() throws {
        let declarations = try SwiftDeclarationScanner.scan(source: """
        struct S {
            func f() {
                self.g(a: 1)
                S.h { }
                x.y.z(1, b: 2) { } c: { }
                S(v: 1)
                Self.init(v: 2)
                k()
            }
        }
        """, path: "S.swift")
        let sites = try XCTUnwrap(declarations.first { $0.name == "f()" }).callSites
        XCTAssertEqual(sites.map(\.name), ["g", "h", "z", "init", "init", "k"])
        XCTAssertEqual(sites.map(\.base), [.selfValue, .type("S"), .path(["x", "y"]), .type("S"), .type("S"), .none])
        XCTAssertEqual(sites.map(\.labels), [["a"], ["*"], ["_", "b", "*", "c"], ["v"], ["v"], []])
        XCTAssertEqual(sites.map(\.line), [3, 4, 5, 6, 7, 8])
    }

    // MARK: Overloads

    func testArityLabelsDefaultsAndTrailingClosuresPickOneOverload() throws {
        try assertResolutions(["Loader.swift": """
        struct Loader {
            func load() {}
            func load(_ id: Int) {}
            func load(from path: String) {}
            func load(from path: String, options: Int = 0) {}
            func load(from path: String, retries: Int, _ done: () -> Void) {}
            func fetch(id: Int, cache: Bool = true) {}
            func fetch(name: String) {}
            func run(_ body: () -> Void) {}
            func run(times: Int = 1, _ body: () -> Void) {}
            func animate(duration: Double, animations: () -> Void, completion: (() -> Void)? = nil) {}
            func log(_ items: Any...) {}
            func show(_ value: Int) {}
            func show(_ value: String) {}
            func caller() {
                load(); load(7); load(from: "a"); load(from: "a", options: 1)   // → Loader.load(); Loader.load(_:); Loader.load(from:); Loader.load(from:options:)
                load(from: "a", retries: 2) { }                                 // → Loader.load(from:retries:_:)
                fetch(id: 1); fetch(id: 1, cache: false); fetch(name: "n")      // → Loader.fetch(id:cache:); Loader.fetch(id:cache:); Loader.fetch(name:)
                run { }; run(times: 2) { }                                      // → Loader.run(_:); Loader.run(times:_:)
                animate(duration: 1) { } completion: { }                        // → Loader.animate(duration:animations:completion:)
                animate(duration: 1) { }                                        // → Loader.animate(duration:animations:completion:)
                log(); log(1, 2, 3)                                             // → Loader.log(_:); Loader.log(_:)
                show(1)                                                         // → Loader.show(_:) | Loader.show(_:)
            }
        }
        """])
    }

    func testStaticAndInstanceMembersFollowTheReceiverAndTheContext() throws {
        try assertResolutions(["Factory.swift": """
        struct Factory {
            static func make() -> Factory { Factory() }                         // → Factory
            func make() -> Int { 0 }
            func instanceCaller() -> Int { make() + self.make() }               // → Factory.make(); Factory.make()
            static func staticCaller() -> Factory { _ = make(); return Self.make() } // → static Factory.make(); static Factory.make()
            static func viaSelf() -> Factory { self.make() }                    // → static Factory.make()
            func viaType() -> Factory { Factory.make() }                        // → static Factory.make()
        }
        func outside(_ factory: Factory) -> Int { factory.make() }              // → Factory.make()
        protocol Body { static func update(_ x: Int); func describe() }
        func run<B: Body>(_ type: B.Type, _ body: B) { B.update(1); body.describe() } // → static Body.update(_:); Body.describe()
        func each<B>(_ body: B) where B: Body { body.describe() }               // → Body.describe()
        """], marksStatic: true)
    }

    func testReceiversWhoseTypeIsEvident() throws {
        try assertResolutions(["Receivers.swift": """
        final class Cache {
            static let shared = Cache()
            var stores: [Store] = []
            func load() {}
            static func make() -> Cache { Cache() }                             // → Cache
            func store(named name: String) -> Store? { nil }
        }
        final class Store {
            func load() {}
            func load(_ id: Int) {}
            func map(_ transform: (Int) -> Int) {}
            func render() {}
        }
        extension Array { func render() {} }
        func receivers(_ cache: Cache, _ values: [Int], _ names: [String: Int]) {
            Cache.make().load()                                                 // → Cache.load(); static Cache.make()
            Cache.shared.load()                                                 // → Cache.load()
            Cache().load()                                                      // → Cache; Cache.load()
            let made = Cache.make()                                             // → static Cache.make()
            made.load()                                                         // → Cache.load()
            guard let store = cache.store(named: "a") else { return }           // → Cache.store(named:)
            store.load(1)                                                       // → Store.load(_:)
            for item in cache.stores { item.load() }                            // → Store.load()
            values.map { $0 }; names.map { $0 }                                 // → ?; ?
            [1, 2].render(); "text".render()                                    // → Array.render(); ?
            FileManager.default.render()                                        // → ?
        }
        """], marksStatic: true)
    }

    func testSameNamedMembersOfDifferentTypesNeedTheReceiver() throws {
        try assertResolutions(["Types.swift": """
        final class Disk { func load() {}; func open() -> Disk { self } }
        final class Network { func load() {} }
        func callers(_ disk: Disk, _ any: [AnyObject]) {
            disk.load(); Network().load()                                       // → Disk.load(); Network; Network.load()
            disk.open().load()                                                  // → Disk.load(); Disk.open()
            (any[0] as! Disk).load()                                            // → Disk.load() | Network.load()
            NSView().load(); Foreign.make().load()                              // → ?; ?; ?; Disk.load() | Network.load()
        }
        """])
    }

    func testDeclarationsRepeatedAcrossIfBranchesAreOneCertainTarget() throws {
        let source = """
        #if os(Windows)
        func rawGet() -> Int { 1 }
        #else
        func rawGet() -> Int { 2 }
        #endif
        func show(_ value: Int) {}
        func show(_ value: String) {}
        func use() { _ = rawGet(); show(1) }
        """
        let document = try SwiftCodeGraphSource.document(sources: ["Sources/A/Raw.swift": source], project: "A")
        let use = try XCTUnwrap(document.nodes.first { $0.label == "use" }).id
        let labels = document.links.filter { $0.from == use && $0.type == "calls" }.map { link in
            "\(document.nodes.first { $0.id == link.to }!.label) \(link.label ?? "")"
        }.sorted()
        XCTAssertEqual(labels, ["rawGet call", "rawGet call", "show possible call", "show possible call"],
                       "One function compiled per platform is one target; overloads by type stay possible")
    }
}
