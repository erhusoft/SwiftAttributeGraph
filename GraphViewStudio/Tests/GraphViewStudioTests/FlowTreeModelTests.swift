import XCTest
@testable import GraphViewStudio

/// The Tree view's model: a trigger at the root, its conditions and branches, and the calls in each branch, which
/// open into the called function's own flow.
@MainActor
final class FlowTreeModelTests: XCTestCase {
    private let source = """
    struct App {
        func launch() {
            start()
            if signedIn() {
                showHome()
            } else {
                showLogin()
            }
        }
        func start() { prepare() }
        func prepare() {}
        func signedIn() -> Bool { true }
        func showHome() {
            guard ready() else { return }
            load()
        }
        func showLogin() {}
        func ready() -> Bool { true }
        func load() { load() }
        func onTap() { showHome() }
    }
    """

    private func makeModel() throws -> (FlowTreeModel, ProjectMap) {
        let map = try ProjectMapGenerator.generate(sources: ["Sources/App/Core/App.swift": source], project: "App")
        let model = FlowTreeModel()
        model.setMap(map)
        return (model, map)
    }

    private func id(_ name: String, in map: ProjectMap) throws -> String {
        try XCTUnwrap(map.nodes.first { $0.name == name && $0.kind == .function }).id
    }

    /// `depth kind title`, one per row.
    private func outline(_ model: FlowTreeModel) -> [String] {
        model.rows.map { String(repeating: "  ", count: $0.depth) + "\($0.kind) \($0.title)" + ($0.hasChildren ? ($0.isExpanded ? " ▾" : " ▸") : "") }
    }

    func testTriggersAreFunctionsNoOneInTheProjectCalls() throws {
        let (model, map) = try makeModel()
        XCTAssertEqual(model.triggers, [try id("launch", in: map), try id("onTap", in: map)])
    }

    func testTriggersHaveACategoryAndTheCountsOfTheirFlow() throws {
        let (model, map) = try makeModel()
        let launch = try id("launch", in: map)
        XCTAssertEqual(model.category(of: launch), .entryPoint)
        XCTAssertEqual(model.category(of: try id("onTap", in: map)), .unreferenced)
        XCTAssertNil(model.category(of: try id("start", in: map)), "A function someone calls is no trigger")
        XCTAssertEqual(model.flowCounts(of: launch).conditions, 1)
        XCTAssertEqual(model.flowCounts(of: launch).actions, 4, "start, signedIn, showHome, showLogin")
        XCTAssertEqual(model.triggerListings, [
            TriggerListing(id: launch, title: "App.launch", module: "Core", category: .entryPoint, conditions: 1, actions: 4),
            TriggerListing(id: try id("onTap", in: map), title: "App.onTap", module: "Core", category: .unreferenced,
                           conditions: 0, actions: 1),
        ])
    }

    func testConditionBranchAndCallRowsTellWhatTheyStandFor() throws {
        let (model, map) = try makeModel()
        let launch = try id("launch", in: map)
        model.rootID = launch
        XCTAssertNil(model.detail(of: "root"), "A trigger is described by its function")

        let condition = try XCTUnwrap(model.rows.first { $0.kind == .condition })
        guard case let .condition(detail)? = model.detail(of: condition.id) else { return XCTFail("No condition detail") }
        XCTAssertEqual(detail.function, launch)
        XCTAssertEqual(detail.condition.kind, .if)
        XCTAssertEqual(detail.condition.text, "signedIn()")
        XCTAssertEqual(detail.condition.line, 4)
        XCTAssertEqual(detail.branches.map(\.title), ["then", "else"])
        XCTAssertEqual(detail.branches.map(\.meaning), ["When the condition holds", "Otherwise"])
        XCTAssertEqual(detail.branches.map(\.actions), [1, 1])
        XCTAssertEqual(detail.testCalls.map(\.name), ["signedIn"])

        let then = try XCTUnwrap(model.rows.first { $0.kind == .branch && $0.title == "then" })
        guard case let .branch(branch)? = model.detail(of: then.id) else { return XCTFail("No branch detail") }
        XCTAssertEqual(branch.condition.text, "signedIn()")
        XCTAssertEqual(branch.title, "then")
        XCTAssertEqual(branch.meaning, "When the condition holds")
        XCTAssertEqual(branch.calls.map(\.name), ["showHome"])

        let home = try XCTUnwrap(model.rows.first { $0.title == "showHome" })
        guard case let .action(call)? = model.detail(of: home.id) else { return XCTFail("No call detail") }
        XCTAssertEqual(call.function, launch)
        XCTAssertEqual(call.call.name, "showHome")
        XCTAssertEqual(call.call.line, 5)
        XCTAssertEqual(call.call.targets, [try id("showHome", in: map)])

        // A call back into an open function keeps the call it comes from.
        model.toggle(home.id)
        let load = try XCTUnwrap(model.rows.first { $0.title == "load" })
        model.toggle(load.id)
        let recursion = try XCTUnwrap(model.rows.first { $0.kind == .recursion })
        guard case let .action(back)? = model.detail(of: recursion.id) else { return XCTFail("No recursion detail") }
        XCTAssertEqual(back.function, try id("load", in: map))
        XCTAssertEqual(recursion.nodeID, try id("load", in: map))
        XCTAssertNil(model.detail(of: "missing"))
    }

    func testReachCountsTheFunctionsAndModulesATriggerLeadsTo() throws {
        let (model, map) = try makeModel()
        let reach = model.reach(of: try id("launch", in: map))
        XCTAssertEqual(reach.functions, 7, "start, prepare, signedIn, showHome, ready, load, showLogin")
        XCTAssertEqual(reach.modules, ["Core"])
        XCTAssertEqual(model.reach(of: try id("prepare", in: map)).functions, 0)
    }

    func testBranchesCountTheCallsNestedInThem() throws {
        // if a { b(); for x in c() { d() } } else { e() }; f()
        let flow = FunctionFlow(conditions: [
            SwiftFlowCondition(kind: .if, text: "a", line: 2, column: 5, parent: nil, branches: ["then", "else"]),
            SwiftFlowCondition(kind: .for, text: "x in c()", line: 4, column: 9, parent: SwiftFlowScope(condition: 0, branch: 0),
                               branches: ["each"]),
        ], actions: [
            .init(name: "b", line: 3, column: 9, parent: SwiftFlowScope(condition: 0, branch: 0), targets: []),
            .init(name: "c", line: 4, column: 18, parent: SwiftFlowScope(condition: 1, branch: SwiftFlowScope.test), targets: []),
            .init(name: "d", line: 5, column: 13, parent: SwiftFlowScope(condition: 1, branch: 0), targets: []),
            .init(name: "e", line: 8, column: 9, parent: SwiftFlowScope(condition: 0, branch: 1), targets: []),
            .init(name: "f", line: 10, column: 5, parent: nil, targets: []),
        ])
        let node = ProjectMap.Node(id: "main", kind: .function, name: "main", path: "Sources/App/Core/Main.swift", line: 1,
                                   documentation: nil, inputs: [], output: nil, unresolvedCalls: [],
                                   properties: [FunctionFlow.property: flow.lines])
        let model = FlowTreeModel()
        model.setMap(ProjectMap(version: 1, project: "App", nodes: [node], edges: []))
        model.rootID = "main"
        let outer = try XCTUnwrap(model.rows.first { $0.kind == .condition && $0.title == "if a" })
        guard case let .condition(detail)? = model.detail(of: outer.id) else { return XCTFail("No condition detail") }
        XCTAssertEqual(detail.branches.map(\.actions), [3, 1], "then holds b, and c and d in the loop")
        let then = try XCTUnwrap(model.rows.first { $0.kind == .branch && $0.title == "then" })
        guard case let .branch(branch)? = model.detail(of: then.id) else { return XCTFail("No branch detail") }
        XCTAssertEqual(branch.calls.map(\.name), ["b", "c", "d"])
        let loop = try XCTUnwrap(model.rows.first { $0.kind == .condition && $0.title == "for x in c()" })
        guard case let .condition(inner)? = model.detail(of: loop.id) else { return XCTFail("No loop detail") }
        XCTAssertEqual(inner.testCalls.map(\.name), ["c"])
        XCTAssertEqual(inner.branches.map(\.meaning), ["Each iteration"])
    }

    func testBranchMeaningsAndConditionKinds() {
        func condition(_ kind: SwiftFlowCondition.Kind, _ text: String = "value") -> SwiftFlowCondition {
            SwiftFlowCondition(kind: kind, text: text, line: 1, column: 1, parent: nil, branches: [])
        }
        XCTAssertEqual(condition(.if).meaning(ofBranch: "then"), "When the condition holds")
        XCTAssertEqual(condition(.if).meaning(ofBranch: "else"), "Otherwise")
        XCTAssertEqual(condition(.guard).meaning(ofBranch: "else"), "Otherwise: the guard fails and leaves the scope")
        XCTAssertEqual(condition(.switch, "state").meaning(ofBranch: "case .done"), "When state matches case .done")
        XCTAssertEqual(condition(.switch, "state").meaning(ofBranch: "default"), "When no other case matches")
        XCTAssertEqual(condition(.for).meaning(ofBranch: "each"), "Each iteration")
        XCTAssertEqual(condition(.while).meaning(ofBranch: "loop"), "Each iteration")
        XCTAssertEqual(condition(.repeat).meaning(ofBranch: "loop"), "Each iteration")
        XCTAssertEqual(condition(.do, "").meaning(ofBranch: "do"), "The body that may throw")
        XCTAssertEqual(condition(.do, "").meaning(ofBranch: "catch"), "When any error is thrown")
        XCTAssertEqual(condition(.do, "").meaning(ofBranch: "catch NetworkError.offline"), "When an error is thrown: catch NetworkError.offline")
        XCTAssertEqual([SwiftFlowCondition.Kind.if, .guard, .switch, .for, .while, .repeat, .do].map { condition($0).kindTitle },
                       ["if statement", "guard statement", "switch", "for-in loop", "while loop", "repeat-while loop", "do-catch"])
    }

    func testTheRootShowsItsConditionsAndBranchesWithCallsClosed() throws {
        let (model, map) = try makeModel()
        model.rootID = try id("launch", in: map)
        XCTAssertEqual(outline(model), [
            "trigger launch ▾",
            "  action start ▸",
            "  condition if signedIn() ▾",
            "    action signedIn",
            "    branch then ▾",
            "      action showHome ▸",
            "    branch else ▾",
            "      action showLogin",
        ])
        XCTAssertEqual(model.rows.first { $0.title == "showHome" }?.nodeID, try id("showHome", in: map))
        XCTAssertEqual(model.rows.first { $0.title == "showHome" }?.owner, "App", "Calls name the type they belong to")
        XCTAssertEqual(model.qualifiedTitle(of: try id("launch", in: map)), "App.launch")
    }

    func testOpeningACallShowsTheCalledFunctionsFlowAndStopsAtRecursion() throws {
        let (model, map) = try makeModel()
        model.rootID = try id("launch", in: map)
        let home = try XCTUnwrap(model.rows.first { $0.title == "showHome" })
        model.toggle(home.id)
        XCTAssertEqual(Array(outline(model)[5...9]), [
            "      action showHome ▾",
            "        condition guard ready() ▾",
            "          action ready",
            "          branch else",
            "        action load ▸",
        ])
        let load = try XCTUnwrap(model.rows.first { $0.title == "load" })
        model.toggle(load.id)
        let inside = try XCTUnwrap(model.rows.firstIndex { $0.id == load.id })
        XCTAssertEqual(model.rows[inside + 1].kind, .recursion, "load calls itself: the tree stops there")
        XCTAssertFalse(model.rows[inside + 1].hasChildren)

        // Closing a branch hides what is under it; opening it again brings back the same rows.
        let before = outline(model)
        let then = try XCTUnwrap(model.rows.first { $0.kind == .branch && $0.title == "then" })
        model.toggle(then.id)
        XCTAssertFalse(model.rows.contains { $0.title == "showHome" })
        model.toggle(then.id)
        XCTAssertEqual(outline(model), before)
    }

    func testExpandAllOpensEveryCallUpToTheLimitAndCollapseAllCloses() throws {
        let (model, map) = try makeModel()
        model.rootID = try id("launch", in: map)
        model.expandAll()
        XCTAssertTrue(model.rows.contains { $0.title == "prepare" }, "start opens into prepare")
        XCTAssertTrue(model.rows.allSatisfy { !$0.hasChildren || $0.isExpanded })
        model.collapseAll()
        XCTAssertEqual(outline(model).count, 8)

        // A new root starts closed again, and a root without flow is a single row.
        model.rootID = try id("showLogin", in: map)
        XCTAssertEqual(outline(model), ["trigger showLogin"])
        model.rootID = nil
        XCTAssertTrue(model.rows.isEmpty)
    }

    func testDeepChainsBuildWithoutRecursion() throws {
        // 3,000 functions, each calling the next: opening every call must not overflow the stack. The map is built
        // directly, so the test measures the tree and not the generator.
        let nodes = (0..<3000).map { index -> ProjectMap.Node in
            let flow = FunctionFlow(conditions: [], actions: index < 2999
                ? [.init(name: "f\(index + 1)", line: index + 1, column: 1, parent: nil, targets: ["f\(index + 1)"])] : [])
            return ProjectMap.Node(id: "f\(index)", kind: .function, name: "f\(index)", path: "Sources/App/Core/Chain.swift",
                                   line: index + 1, documentation: nil, inputs: [], output: nil, unresolvedCalls: [],
                                   properties: flow.isEmpty ? nil : [FunctionFlow.property: flow.lines])
        }
        let model = FlowTreeModel()
        model.setMap(ProjectMap(version: 1, project: "App", nodes: nodes, edges: []))
        model.rowLimit = 10_000
        model.rootID = "f0"
        XCTAssertEqual(model.triggers, ["f0"])
        model.expandAll()
        XCTAssertEqual(model.rows.count, 3000)
        XCTAssertEqual(model.rows.last?.depth, 2999)
        XCTAssertTrue(model.rows.allSatisfy { !$0.hasChildren || $0.isExpanded })
    }
}
