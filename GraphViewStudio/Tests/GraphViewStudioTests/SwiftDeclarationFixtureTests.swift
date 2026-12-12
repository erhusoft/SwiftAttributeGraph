import XCTest
@testable import GraphViewStudio

/// Fixtures for the Swift declaration scanner. Each fixture is real Swift; every declaration the scanner must find
/// is marked on its own line with a trailing `// expect: <entry>` comment (several separated by `;`), and every line
/// without a marker must produce nothing. An entry reads `[local ][static ]<kind> <qualified name>[ : <inherited>]`.
@MainActor
final class SwiftDeclarationFixtureTests: XCTestCase {
    /// Compares the scanner's inventory, in source order, with the `// expect:` markers.
    private func assertInventory(_ source: String, file: StaticString = #filePath, line: UInt = #line) throws {
        var expected: [String] = []
        for (index, text) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard let marker = text.range(of: "// expect: ") else { continue }
            for entry in text[marker.upperBound...].split(separator: ";") {
                expected.append("L\(index + 1) " + entry.trimmingCharacters(in: .whitespaces))
            }
        }
        let found = try SwiftDeclarationScanner.scan(source: source, path: "Fixture.swift").map(\.inventoryLine)
        XCTAssertEqual(found, expected, "\nmissing: \(expected.filter { !found.contains($0) })\nextra: \(found.filter { !expected.contains($0) })",
                       file: file, line: line)
    }

    // MARK: Types and their members

    func testStructMembersPropertiesInitializersOperatorsSubscriptsAndCases() throws {
        try assertInventory("""
        import Foundation

        /// A point.
        public struct Point: Equatable, Sendable {                 // expect: struct Point : Equatable, Sendable
            var x = 0                                              // expect: property Point.x
            let y: Int                                             // expect: property Point.y
            static let origin = Point(x: 0, y: 0)                  // expect: static property Point.origin
            var length: Double {                                   // expect: property Point.length
                let squared = Double(x * x + y * y)
                return squared.squareRoot()
            }
            var (a, b) = (1, 2)                                    // expect: property Point.a; property Point.b
            @available(macOS 14, *)
            init(x: Int, y: Int) {                                 // expect: initializer Point.init(x:y:)
                self.x = x
                self.y = y
                let unused = 0
                _ = unused
            }
            func moved(by delta: Int) -> Point {                   // expect: function Point.moved(by:)
                var copy = self
                copy.x += delta
                return copy
            }
            static func == (lhs: Point, rhs: Point) -> Bool {      // expect: static function Point.==(_:_:)
                lhs.x == rhs.x
            }
            subscript(index: Int) -> Int { index == 0 ? x : y }    // expect: subscript Point.subscript(_:)
            subscript(row row: Int, column: Int) -> Int { row }    // expect: subscript Point.subscript(row:_:)
            enum Axis: CaseIterable {                              // expect: enum Point.Axis : CaseIterable
                case horizontal, vertical                          // expect: case Point.Axis.horizontal; case Point.Axis.vertical
                case diagonal(Int)                                 // expect: case Point.Axis.diagonal
            }
        }
        """)
    }

    func testProtocolsClassesLazyAndObservedPropertiesDeinitAndTypeMethods() throws {
        try assertInventory("""
        protocol Shape: AnyObject {                                // expect: protocol Shape : AnyObject
            associatedtype Unit                                    // expect: associatedtype Shape.Unit
            var area: Double { get }                               // expect: property Shape.area
            func scaled(by factor: Double) -> Self                 // expect: function Shape.scaled(by:)
            init()                                                 // expect: initializer Shape.init()
        }

        final class Circle: Shape {                                // expect: class Circle : Shape
            typealias Unit = Double                                // expect: typealias Circle.Unit
            lazy var cache: [Int] = {                              // expect: property Circle.cache
                let seed = 1
                return [seed]
            }()
            var area: Double { 0 }                                 // expect: property Circle.area
            weak var parent: Circle? {                             // expect: property Circle.parent
                didSet { let changed = true; _ = changed }
            }
            required init() {}                                     // expect: initializer Circle.init()
            deinit {}                                              // expect: deinit Circle.deinit
            class func make(label name: String, _ count: Int = 0) -> Circle { Circle() }  // expect: static function Circle.make(label:_:)
            func scaled(by factor: Double) -> Self {               // expect: function Circle.scaled(by:)
                func clamp(_ value: Double) -> Double { value }    // expect: local function Circle.scaled(by:).clamp(_:)
                struct Scratch { var value = 0 }                   // expect: local struct Circle.scaled(by:).Scratch
                let closure = { (x: Int) -> Int in let doubled = x * 2; return doubled }
                _ = closure(1)
                _ = clamp(factor)
                return self
            }
        }

        actor Store {                                              // expect: actor Store
            var items: [String] = []                               // expect: property Store.items
        }
        """)
    }

    // MARK: Extensions

    func testExtensionsCarryTheirMembersAndConformances() throws {
        try assertInventory("""
        struct Box {}                                              // expect: struct Box
        extension Box: CustomStringConvertible, Hashable {         // expect: extension Box : CustomStringConvertible, Hashable
            var description: String { "Box" }                      // expect: property Box.description
            static var empty: Box { Box() }                        // expect: static property Box.empty
            init(copying other: Box) { self = other }              // expect: initializer Box.init(copying:)
            struct Inner {}                                        // expect: struct Box.Inner
        }
        extension Array where Element == Int {                     // expect: extension Array
            func total() -> Int { reduce(0, +) }                   // expect: function Array.total()
        }
        extension Box.Inner {                                      // expect: extension Box.Inner
            static let shared = Box.Inner()                        // expect: static property Box.Inner.shared
        }
        """)
    }

    // MARK: What must not be found, and what is found twice

    func testCommentsStringsClosuresAndLocalsAreNotDeclarations() throws {
        try assertInventory("""
        // func commented() {}
        /* struct Hidden {} */
        /// func documented() {}
        let text = "func inString() {} struct S {}"                 // expect: property text
        let handler: (Int) -> Void = { value in                    // expect: property handler
            let local = value
            func helper() {}                                       // expect: local function helper()
            _ = local
        }
        var counter = 0 {                                          // expect: property counter
            willSet { let next = newValue; _ = next }
        }
        func outer() {                                             // expect: function outer()
            var total = 0
            for item in [1, 2] { let doubled = item * 2; total += doubled }
            if let value = Optional(total) { _ = value }
            _ = { () -> Int in let inner = 1; return inner }()
        }
        enum Mode: String { case a = "a" }                         // expect: enum Mode : String; case Mode.a
        enum Kind: Int { case `class` = 1, `struct` }              // expect: enum Kind : Int; case Kind.class; case Kind.struct
        struct ID { static let `nil` = ID() }                      // expect: struct ID; static property ID.nil
        func `default`(`in` value: Int) {}                         // expect: function default(in:)
        typealias Handler = (Mode) -> Void                         // expect: typealias Handler
        """)
    }

    func testEveryConditionalCompilationBranchIsScanned() throws {
        try assertInventory("""
        #if os(macOS)
        func platformName() -> String { "macOS" }                  // expect: function platformName()
        #elseif os(Windows)
        func platformName() -> String { "Windows" }                // expect: function platformName()
        #else
        struct Unsupported {}                                      // expect: struct Unsupported
        #endif
        struct Host {                                              // expect: struct Host
            #if DEBUG
            var trace = true                                       // expect: property Host.trace
            #endif
        }
        """)
    }

    // MARK: Details the graph needs

    func testFunctionsRecordCallsSignatureDocumentationAndPosition() throws {
        let declarations = try SwiftDeclarationScanner.scan(source: """
        /// Doubles a value.
        /// Second line.
        func double(_ value: Int, times: Int = 2) -> Int {
            let mapped = [value].map { helper($0) }
            func nested() { inner() }
            nested()
            return Swift.max(mapped[0], 0)
        }
        func helper(_ value: Int) -> Int { value }
        """, path: "Sources/Demo/Math.swift")
        let double = try XCTUnwrap(declarations.first { $0.baseName == "double" })
        XCTAssertEqual(double.name, "double(_:times:)")
        XCTAssertEqual(double.calls, ["map", "helper", "nested", "max"], "Calls inside closures count; a local function's do not")
        XCTAssertEqual(double.inputs, ["_ value: Int", "times: Int = 2"])
        XCTAssertEqual(double.output, "Int")
        XCTAssertEqual(double.documentation, "Doubles a value.\nSecond line.")
        XCTAssertEqual(double.line, 3)
        XCTAssertEqual(double.column, 1)
        XCTAssertEqual(declarations.first { $0.baseName == "nested" }?.calls, ["inner"])
        XCTAssertNil(declarations.first { $0.baseName == "helper" }?.documentation)
    }

    /// Counts what the scanner finds in SwiftAttributeGraph; run with `GVS_INVENTORY=1`.
    func testFrameworkInventory() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["GVS_INVENTORY"] == "1", "Set GVS_INVENTORY=1 to measure")
        let directory = try ProjectMapGenerator.sourceDirectory(root: SourceDocumentation().root)
        let sources = try SwiftCodeGraphSource.readSources(in: directory, project: "SwiftAttributeGraph")
        var counts: [String: Int] = [:]
        for (path, source) in sources {
            for declaration in try SwiftDeclarationScanner.scan(source: source, path: path) {
                let key = (declaration.isLocal ? "local " : "") + declaration.kind.rawValue
                counts[key, default: 0] += 1
            }
        }
        print("GVS_INVENTORY files=\(sources.count) " + counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
        let display = ProjectGraphDisplay(map: try ProjectMap(document: SwiftCodeGraphSource.document(sources: sources, project: "SwiftAttributeGraph")))
        let statistics = display.statistics
        print("GVS_INVENTORY map: \(display.map.nodes.count) nodes, \(display.map.edges.count) links, shown by default "
              + "\(display.graph(allNodes: true, hiddenTypes: display.defaultHiddenTypes).nodes.count); \(statistics.caption); "
              + "unresolved \(statistics.unresolvedCalls)")
        if let output = ProcessInfo.processInfo.environment["GVS_INVENTORY_OUT"] {
            var map = display.map
            map.sourceDirectory = directory.path
            try JSONGraphSource.export(GraphDocument(map: map), to: URL(fileURLWithPath: output))
        }
    }

    func testSyntaxErrorsAreReported() {
        XCTAssertThrowsError(try SwiftDeclarationScanner.scan(source: "func broken(", path: "Broken.swift"))
    }
}
