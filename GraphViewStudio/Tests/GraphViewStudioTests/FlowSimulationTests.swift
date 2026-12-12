import XCTest
@testable import GraphViewStudio

final class FlowSimulationTests: XCTestCase {
    private let function = FlowFunctionReference(
        signature: .init(qualifiedName: "HTTPClient.fetchTasks", inputs: ["limit: Int"], output: "Bool"),
        path: "HTTPClient.swift")

    private func scenario(stub: String?) throws -> (FlowDesign, String, String, String) {
        var design = FlowDesign()
        design.variables = try FlowVariable.parse("loading = false\nloaded = false")
        let home = design.addScreen(named: "Home")
        let tasks = design.addScreen(named: "Tasks")
        design.setStartScreen(home)
        let button = design.addEvent(to: home, title: "Load Tasks", kind: "Button")
        design.addAction(.setVariable(name: "loading", expression: "true"), to: button)
        let call = design.addAction(.callFunction(function: function), to: button)
        design.setCall(call, .init(arguments: ["10"], resultVariable: "loaded", stub: stub))
        let check = design.add(.condition(expression: "loaded"), into: .init(event: button))
        design.add(.action(.openPage(target: tasks, style: .push)), into: .init(event: button, parent: check))
        design.add(.action(.showAlert(title: "Could not load tasks")), into: .init(event: button, parent: check, branch: .otherwise))
        design.addAction(.setVariable(name: "loading", expression: "false"), to: button)
        return (design, home, tasks, button)
    }

    func testScenarioUsesSimulatedReturnForEitherBranchAndDisplaysErrors() throws {
        for stub in ["arg1 == 10", "false", nil] as [String?] {
            let (design, home, tasks, button) = try scenario(stub: stub)
            var simulator = FlowSimulator(design: design, flow: UserFlow().applying(design))
            XCTAssertEqual(simulator.activeScreen, home)
            simulator.fire(button)
            simulator.step()
            XCTAssertEqual(simulator.variables["loading"], .boolean(true))
            drain(&simulator)
            if stub == nil {
                XCTAssertEqual(simulator.status, .failed)
                XCTAssertTrue(simulator.trace.last?.message.contains("simulated return") == true)
            } else {
                XCTAssertEqual(simulator.status, .idle)
                XCTAssertEqual(simulator.activeScreen, stub == "false" ? home : tasks)
                XCTAssertEqual(simulator.alert, stub == "false" ? "Could not load tasks" : nil)
                XCTAssertEqual(simulator.variables["loading"], .boolean(false))
                XCTAssertTrue(simulator.trace.contains { $0.message.contains("HTTPClient.fetchTasks") && $0.message.contains("Simulated") })
            }
        }
    }

    func testNestedLoopsAndAnimationCompletionKeepScopedItemsAndVirtualTime() throws {
        var design = FlowDesign()
        design.variables = try FlowVariable.parse(#"output = """#)
        let screen = design.addScreen(named: "Home")
        let event = design.addEvent(to: screen, title: "Start", kind: "Button")
        let loop = design.add(.loop(expression: #"["a", "b"]"#), into: .init(event: event))
        let inner = design.add(.loop(expression: "2"), into: .init(event: event, parent: loop))
        let delay = design.add(.delay(seconds: 0.2), into: .init(event: event, parent: inner))
        design.setDelayExpression(delay, "0.05 * (loopIndex + 1)")
        let animation = design.add(.animate(duration: "0.25", curve: .linear), into: .init(event: event, parent: loop))
        design.add(.action(.setVariable(name: "output", expression: "output + loopValue")),
                   into: .init(event: event, parent: animation, branch: .onComplete))
        var simulator = FlowSimulator(design: design, flow: UserFlow().applying(design))
        simulator.fire(event)
        drain(&simulator)
        XCTAssertEqual(simulator.status, .idle)
        XCTAssertEqual(simulator.variables["output"], .string("ab"))
        XCTAssertEqual(simulator.time, 0.8, accuracy: 0.000_01)
        XCTAssertTrue(simulator.trace.contains { $0.message.contains("On Complete") })
        XCTAssertNil(simulator.variables["loopValue"])
    }

    func testTimerAndGesturePayloadsAndCancellation() throws {
        var design = FlowDesign()
        design.variables = try FlowVariable.parse("ticks = 0\ndrag = 0\nscroll = 0")
        let screen = design.addScreen(named: "Input")
        let timer = design.addEvent(to: screen, title: "Tick", kind: "onTimer")
        design.setTrigger(timer, .init(timerInterval: 0.5, timerRepeats: true))
        design.addAction(.setVariable(name: "ticks", expression: "timerTick"), to: timer)
        let drag = design.addEvent(to: screen, title: "Drag", kind: "onDrag")
        design.addAction(.setVariable(name: "drag", expression: "dragX - dragY"), to: drag)
        let scroll = design.addEvent(to: screen, title: "Scroll", kind: "onScroll")
        design.addAction(.setVariable(name: "scroll", expression: "scrollY"), to: scroll)

        var simulator = FlowSimulator(design: design, flow: UserFlow().applying(design))
        simulator.advance(by: 1)
        drain(&simulator)
        XCTAssertEqual(simulator.variables["ticks"], .number(2))
        simulator.fire(drag, input: .offset(x: 12, y: 3))
        drain(&simulator)
        XCTAssertEqual(simulator.variables["drag"], .number(9))
        simulator.fire(scroll, input: .offset(x: 0, y: -21))
        drain(&simulator)
        XCTAssertEqual(simulator.variables["scroll"], .number(-21))
        simulator.fire(drag, input: .offset(x: 100, y: 0))
        simulator.cancel()
        drain(&simulator)
        XCTAssertEqual(simulator.status, .cancelled)
        XCTAssertEqual(simulator.variables["drag"], .number(9))
    }

    func testLimitsAndMissingVariablesAreExplicit() throws {
        var design = FlowDesign()
        let screen = design.addScreen(named: "Home")
        let event = design.addEvent(to: screen, title: "Loop", kind: "Button")
        design.add(.loop(expression: "99999"), into: .init(event: event))
        var simulator = FlowSimulator(design: design, flow: UserFlow().applying(design))
        simulator.fire(event)
        drain(&simulator)
        XCTAssertTrue(simulator.trace.last?.message.contains("iterations") == true)
        XCTAssertEqual(simulator.status, .failed)
        design.nodes.removeAll()
        design.addAction(.setVariable(name: "missing", expression: "true"), to: event)
        simulator = FlowSimulator(design: design, flow: UserFlow().applying(design))
        simulator.fire(event)
        drain(&simulator)
        XCTAssertTrue(simulator.trace.last?.message.contains("missing") == true)
        XCTAssertEqual(simulator.status, .failed)
    }

    private func drain(_ simulator: inout FlowSimulator) {
        for _ in 0..<4_000 {
            switch simulator.status {
            case .running: simulator.step()
            case .waiting: simulator.advanceToNextWork()
            default: return
            }
        }
        XCTFail("Simulation failed to complete within the test limit")
    }
}
