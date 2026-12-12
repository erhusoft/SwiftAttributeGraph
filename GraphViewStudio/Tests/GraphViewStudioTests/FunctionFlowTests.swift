import XCTest
@testable import GraphViewStudio

/// The scanner records each function's conditions (`if`, `guard`, `switch`, loops, `do`/`catch`) and the branch each
/// call is written in; the generator stores that as the function node's flow.
@MainActor
final class FunctionFlowTests: XCTestCase {
    private let source = """
    struct S {
        func handle(_ action: String, id: Int) {
            guard let task = find(id) else { return }
            if action == "done" {
                save(task)
            } else if action == "later" {
                snooze(task)
            } else {
                drop()
            }
            switch id {
            case 0: zero()
            default: other()
            }
            for item in items() { visit(item) }
            do { try risky() } catch { recover() }
            finish()
        }
        func find(_ id: Int) -> Int? { nil }
        func save(_ task: Int) {}
        func snooze(_ task: Int) {}
        func drop() {}
        func zero() {}
        func other() {}
        func items() -> [Int] { [] }
        func visit(_ item: Int) {}
        func risky() throws {}
        func recover() {}
        func finish() {}
    }
    """

    private func scope(_ scope: SwiftFlowScope?) -> String {
        guard let scope else { return "body" }
        return "c\(scope.condition)." + (scope.branch == SwiftFlowScope.test ? "test" : "\(scope.branch)")
    }

    func testScannerRecordsConditionsAndTheBranchOfEachCall() throws {
        let declarations = try SwiftDeclarationScanner.scan(source: source, path: "S.swift")
        let handle = try XCTUnwrap(declarations.first { $0.baseName == "handle" })
        XCTAssertEqual(handle.conditions.map { "\($0.kind.rawValue) \($0.text) \($0.branches) in \(scope($0.parent))" }, [
            "guard let task = find(id) [\"else\"] in body",
            "if action == \"done\" [\"then\", \"else\"] in body",
            "if action == \"later\" [\"then\", \"else\"] in c1.1",
            "switch id [\"case 0\", \"default\"] in body",
            "for item in items() [\"each\"] in body",
            "do  [\"do\", \"catch\"] in body",
        ])
        XCTAssertEqual(handle.callSites.map { "\($0.name) \(scope($0.scope))" }, [
            "find c0.test", "save c1.0", "snooze c2.0", "drop c2.1", "zero c3.0", "other c3.1",
            "items c4.test", "visit c4.0", "risky c5.0", "recover c5.1", "finish body",
        ])
        XCTAssertTrue(try XCTUnwrap(declarations.first { $0.baseName == "save" }).conditions.isEmpty)
    }

    func testFlowRoundTripsThroughItsStoredLines() {
        let flow = FunctionFlow(
            conditions: [.init(kind: .if, text: "a\tb  c", line: 3, column: 5, parent: nil, branches: ["then", "else"]),
                         .init(kind: .switch, text: "x", line: 4, column: 9, parent: .init(condition: 0, branch: 1), branches: ["case .a, .b", "default"])],
            actions: [.init(name: "go", line: 3, column: 8, parent: .init(condition: 0, branch: SwiftFlowScope.test), targets: ["f:1", "f:2"]),
                      .init(name: "stop", line: 9, column: 1, parent: nil, targets: [])])
        let decoded = FunctionFlow(lines: flow.lines)
        XCTAssertEqual(decoded.conditions[0].text, "a b c", "Whitespace folds to single spaces")
        var expected = flow
        expected.conditions[0].text = "a b c"
        XCTAssertEqual(decoded, expected)
        XCTAssertEqual(FunctionFlow(lines: []), FunctionFlow(conditions: [], actions: []))
    }

    func testGeneratedMapsStoreEachFunctionsFlowWithTheCallTargets() throws {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/S.swift": source], project: "App")
        let handle = try XCTUnwrap(map.nodes.first { $0.name == "handle" })
        let flow = FunctionFlow(lines: try XCTUnwrap(handle.properties?[FunctionFlow.property]))
        XCTAssertEqual(flow.conditions.count, 6)
        let save = try XCTUnwrap(map.nodes.first { $0.name == "save" })
        let call = try XCTUnwrap(flow.actions.first { $0.name == "save" })
        XCTAssertEqual(call.targets, [save.id])
        XCTAssertEqual(call.parent, SwiftFlowScope(condition: 1, branch: 0))
        // The flow survives saving and loading in both map formats.
        let neutral = try ProjectMap(document: GraphDocument(map: map))
        XCTAssertEqual(neutral.nodes.first { $0.id == handle.id }?.properties?[FunctionFlow.property],
                       handle.properties?[FunctionFlow.property])
        let decoded = try JSONDecoder().decode(ProjectMap.self, from: JSONEncoder().encode(map))
        XCTAssertEqual(decoded.nodes.first { $0.id == handle.id }?.properties?[FunctionFlow.property],
                       handle.properties?[FunctionFlow.property])
        // A function with no calls stores no flow.
        XCTAssertNil(try XCTUnwrap(map.nodes.first { $0.name == "drop" }).properties?[FunctionFlow.property])
    }
}
