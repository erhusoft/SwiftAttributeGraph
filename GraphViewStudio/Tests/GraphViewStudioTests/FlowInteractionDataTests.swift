import XCTest
@testable import GraphViewStudio

final class FlowInteractionDataTests: XCTestCase {
    func testExpressionsHandleScalarsCollectionsPrecedenceAndShortCircuit() throws {
        let variables: [String: FlowValue] = ["count": .number(3), "done": .boolean(false)]
        XCTAssertEqual(try FlowExpression.evaluate("2 * (count + 1) == 8 && !done", variables: variables), .boolean(true))
        XCTAssertEqual(try FlowExpression.evaluate("true || unavailable", variables: variables), .boolean(true))
        XCTAssertEqual(try FlowExpression.evaluate(#""ready" + "!" "#), .string("ready!"))
        XCTAssertEqual(try FlowExpression.evaluate(#"[1, "two", false, null]"#),
                       .array([.number(1), .string("two"), .boolean(false), .null]))
        XCTAssertThrowsError(try FlowExpression.evaluate("done && (", variables: variables))
        XCTAssertEqual(try FlowExpression.evaluate(FlowValue.number(1.25).description), .number(1.25))
        XCTAssertThrowsError(try FlowExpression.evaluate("1 / 0"))
        XCTAssertThrowsError(try FlowExpression.evaluate("abs(1)"))
        XCTAssertThrowsError(try FlowExpression.evaluate("[[1]]"))
        XCTAssertThrowsError(try FlowExpression.evaluate(String(repeating: "(", count: 8_193)))
    }

    func testVariableDefinitionsCanReferToEarlierVariables() throws {
        let variables = try FlowVariable.parse("count = 3\nready = count > 0")
        XCTAssertEqual(try FlowVariable.initialValues(variables), ["count": .number(3), "ready": .boolean(true)])
        XCTAssertThrowsError(try FlowVariable.parse("ready = true\nready = false"))
        XCTAssertThrowsError(try FlowVariable.parse("loopIndex = 0"))
        XCTAssertThrowsError(try FlowVariable.parse("ready = missing"))
    }

    func testCopyAndPrefabKeepSimulationSettingsAndReadLegacyCalls() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Home")
        let event = design.addEvent(to: screen, title: "Load", kind: "onTimer")
        design.setTrigger(event, .init(timerInterval: 0.5, timerRepeats: false))
        let reference = FlowFunctionReference(signature: .init(qualifiedName: "API.load", inputs: ["limit: Int"], output: "Bool"),
                                              path: "API.swift")
        let call = design.addAction(.callFunction(function: reference), to: event)
        let legacy = try JSONEncoder().encode(design)
        XCTAssertNil(try JSONDecoder().decode(FlowDesign.self, from: legacy).node(call)?.call)
        let settings = FlowCallSettings(arguments: ["2"], resultVariable: "loaded", stub: "arg1 > 0")
        design.setCall(call, settings)
        let copied = try XCTUnwrap(design.duplicate(event))
        XCTAssertEqual(design.actions(of: copied).first?.call, settings)
        XCTAssertEqual(design.events.last?.input?.interval, 0.5)
        let flow = UserFlow().applying(design)
        let prefab = try XCTUnwrap(FlowPrefab.capture(event, named: "Load", flow: flow, design: design))
        let inserted = try XCTUnwrap(design.insertPrefab(prefab, on: screen, screens: flow.screens))
        XCTAssertEqual(design.actions(of: inserted).first?.call, settings)
        XCTAssertEqual(design.actions(of: inserted).first?.action?.function, reference.portable)
        XCTAssertEqual(design.events.last?.input?.repeats, false)
    }

    func testBlocksHaveIndependentBranchesAndCallSettingsRoundTrip() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Home")
        let event = design.addEvent(to: screen, title: "Drag", kind: "onDrag")
        let animation = design.add(.animate(duration: "0.3", curve: .easeInOut), into: .init(event: event))
        let completion = FlowDesign.completionID(of: animation)
        let list = try XCTUnwrap(design.container(into: completion))
        XCTAssertEqual(list.branch, .onComplete)
        let loop = design.add(.loop(expression: "3"), into: list)
        let call = design.add(.action(.callFunction(function: nil)), into: .init(event: event, parent: loop))
        design.setCall(call, .init(arguments: ["loopIndex"], resultVariable: "last", stub: "42"))
        design.variables = try FlowVariable.parse("last = 0")
        let delay = design.add(.delay(seconds: 0.5), into: .init(event: event, parent: loop))
        design.setDelayExpression(delay, "0.1 + loopIndex")
        XCTAssertEqual(design.node(delay)?.delayExpression, "0.1 + loopIndex")

        let flow = UserFlow().applying(design)
        XCTAssertEqual(flow.event(event)?.steps.map(\.id), [animation, completion, loop, call, delay])
        XCTAssertEqual(flow.step(completion)?.title, "On Complete")
        XCTAssertEqual(try JSONDecoder().decode(FlowDesign.self, from: JSONEncoder().encode(design)), design)
        XCTAssertTrue(FlowDesign.eventKinds.contains("onTimer"))
        XCTAssertTrue(FlowDesign.eventKinds.contains("onScroll"))
        XCTAssertEqual(FlowLibrary.item(id: "action.setVariable")?.title, "Set Variable")
    }
}
