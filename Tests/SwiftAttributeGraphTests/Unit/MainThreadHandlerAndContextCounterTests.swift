import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Priority 7 of the parity audit, measured against native AttributeGraph (macOS 15.8.3) with isolated probes in Debug and Release.
///
/// - `contextThreadUpdating` / `threadUpdating` look at the whole chain of update stacks of the thread and every frame of
///   each (`Graph::is_context_updating` `0x1b1a4f598`, `Graph::Context::thread_is_updating` `0x1b1a531d4`,
///   `Graph::thread_is_updating` `0x1b1a53194`, selectors 6 and 7 of `_AGGraphGetCounter` `0x1b1a6c4dc`), not only the top frame.
/// - `withMainThreadHandler` (`_AGGraphWithMainThreadHandler` `0x1b1a6cb18`) stores the handler and calls the body, with no thread
///   check; `update_attribute` (`0x1b1a4edf0`) counts the update and calls `call_main_handler` (`0x1b1a54190`) on the thread that reads.
@Suite struct MainThreadHandlerAndContextCounterTests {
    private final class Log { var lines: [String] = [] }

    /// A rule of `g1` reads a dirty rule of `g2 = Graph(shared: g1)`: inside it, `g1` still counts as updating (probe `g1n`).
    @Test func nestedReadBetweenSharedHandlesSeesTheWholeStack() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let g3 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1), s2 = Subgraph(graph: g2)
        let log = Log()
        func line(_ tag: String) {
            log.lines.append("\(tag) ctu=\(g1.counter(for: .contextThreadUpdating)),\(g2.counter(for: .contextThreadUpdating)),\(g3.counter(for: .contextThreadUpdating)) tu=\(g1.counter(for: .threadUpdating)),\(g2.counter(for: .threadUpdating)),\(g3.counter(for: .threadUpdating))")
        }
        let b = s2.apply { g2.makeRule { () -> Int in line("B"); return 42 } }
        let a = s1.apply { g1.makeRule { () -> Int in line("A0"); let v = b.value; line("A1"); return v + 1 } }
        line("outside")
        #expect(a.value == 43)
        line("after")
        #expect(log.lines == [
            "outside ctu=0,0,0 tu=0,0,0",
            "A0 ctu=1,0,0 tu=1,1,1",
            "B ctu=1,1,0 tu=1,1,1",
            "A1 ctu=1,0,0 tu=1,1,1",
            "after ctu=0,0,0 tu=0,0,0",
        ])
        withExtendedLifetime((g1, g2, g3, s1, s2)) {}
    }

    /// Native counts the update (`updates`, and `mainThreadUpdates` for a main-thread rule) when `update_attribute` starts, before
    /// calling the handler, and adds one more main update after the handler returns (probe `mc`). The engine matches.
    @Test func handlerCountersAreCountedWhereNativeCountsThem() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let log = Log()
        func cs(_ tag: String) { log.lines.append("\(tag) upd=\(graph.counter(for: .updates)) main=\(graph.counter(for: .mainThreadUpdates))") }
        let r = graph.makeRule { () -> Int in cs("rule"); return a.value + 1 }
        cs("start")
        graph.withMainThreadHandler({ run in cs("in"); run(); cs("out") }) {
            _ = r.value
            cs("after read")
            graph.setValue(5, for: a)
            _ = r.value
            cs("after read2")
        }
        #expect(log.lines == [
            "start upd=0 main=0",
            "in upd=1 main=1", "rule upd=1 main=1", "out upd=1 main=1", "after read upd=1 main=2",
            "in upd=2 main=3", "rule upd=2 main=3", "out upd=2 main=3", "after read2 upd=2 main=4",
        ])
    }

    /// The totals of both counters after the same sequence agree (native and engine).
    @Test func handlerCountersEndWithTheSameTotals() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let r = graph.makeRule { () -> Int in a.value + 1 }
        graph.withMainThreadHandler({ run in run() }) {
            _ = r.value
            graph.setValue(5, for: a)
            _ = r.value
        }
        #expect(graph.counter(for: .updates) == 2)
        #expect(graph.counter(for: .mainThreadUpdates) == 4)
    }

    #if DEBUG
    /// Debug builds of the engine stop on a use from another thread (`Graph.assertOwnThread`, an engine policy); native has no such check.
    @Test func withMainThreadHandlerFromAnotherThreadStopsInDebugBuilds() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let thread = Thread { graph.withMainThreadHandler({ run in run() }) {} }
            thread.start()
            while !thread.isFinished { Thread.sleep(forTimeInterval: 0.01) }
        }
    }
    #else
    /// From a secondary thread the handler is called on that thread, the rule runs where the handler runs it, and the order is
    /// body, handler in, rule, handler out (probes `m2`, `m3`; native has no thread check, the engine only in Debug builds).
    @Test func withMainThreadHandlerFromAnotherThreadCallsTheHandlerOnThatThread() {
        nonisolated(unsafe) let graph = Graph()
        let a = graph.makeInput(1)
        nonisolated(unsafe) let log = Log()
        nonisolated(unsafe) let creator = Thread.current
        nonisolated(unsafe) let tag: (String) -> Void = { name in log.lines.append("\(name) \(Thread.current === creator ? "creator" : "other")") }
        nonisolated(unsafe) let r = graph.makeRule { () -> Int in tag("rule"); return a.value + 1 }
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            graph.withMainThreadHandler({ run in tag("in"); run(); tag("out") }) {
                tag("body")
                log.lines.append("read=\(r.value)")
            }
            done.signal()
        }
        thread.start()
        done.wait()
        #expect(log.lines == ["body other", "in other", "rule other", "out other", "read=2"])
    }
    #endif
}
