import Testing
@testable import SwiftAttributeGraph

/// Version the edge from `a` into a reader that is not running has seen, for external reads (`Graph.inputValue(of:for:)`).
/// Native keeps no version on its 5-byte edges (id + flags: `0x8` changed, `0x10` used), so its observable effect is whether the
/// reader runs again; here the engine's `seenVersion` is read through internals to show where that effect is lost (probe `rb`:
/// native reruns the reader, the engine does not). The existing-edge path of `Graph.addInput` already leaves the version alone
/// (fuzzer seed 19905); `NodeTable.markRead` moves it for every consumer.
@Suite struct InputValueSeenVersionTests {
    private struct Snapshot { let version: UInt32; let seen: UInt32?; let runs: Int }

    private func scenario(_ steps: (Graph, Attribute<Int>, Attribute<Int>) -> Void) -> (Graph, Attribute<Int>, Attribute<Int>, () -> Snapshot) {
        let graph = Graph()
        let a = graph.makeInput(1)
        final class Runs { var n = 0 }
        let runs = Runs()
        let t = graph.makeRule { () -> Int in runs.n += 1; return 100 }
        _ = graph.value(of: t)
        let snapshot = {
            Snapshot(version: graph.table.versions[Int(a.id.index)],
                     seen: graph.table.inputs[Int(t.id.index)].first?.seenVersion, runs: runs.n)
        }
        steps(graph, a, t)
        return (graph, a, t, snapshot)
    }

    /// A new edge made by an external read records the version of the source at that moment (native: the edge is created
    /// unchanged when the reader is clean).
    @Test func firstExternalReadRecordsTheCurrentVersion() {
        var t: Attribute<Int>!
        let (graph, a, tt, snap) = scenario { g, a, tr in t = tr; _ = g.inputValue(of: a, for: tr.erased) }
        _ = graph; _ = a; _ = tt
        let s = snap()
        #expect(s.seen == s.version)
    }

    /// Measured natively (`rb`): after the source changes, a second external read leaves the reader dirty and it runs again.
    /// The engine moves `seenVersion` to the new version on that second read, so the reader finds nothing changed.
    @Test func aRepeatedExternalReadKeepsTheVersionTheEdgeSaw() {
        let (graph, a, t, snap) = scenario { g, a, t in
            _ = g.inputValue(of: a, for: t.erased)
        }
        let first = snap()
        graph.setValue(2, for: a)
        _ = graph.inputValue(of: a, for: t.erased)
        let second = snap()
        #expect(second.seen == first.seen)
        _ = graph.value(of: t)
        #expect(snap().runs == 2)
    }

    /// While the reader itself is running, a read of an existing edge does move the version (the read value is the seen one).
    @Test func aReadFromTheRunningReaderMovesTheVersion() {
        let graph = Graph()
        let a = graph.makeInput(1)
        let tick = graph.makeInput(0)
        let t = graph.makeRule { () -> Int in _ = tick.value; return a.value }
        _ = graph.value(of: t)
        graph.setValue(2, for: a)
        _ = graph.value(of: t)
        let edge = graph.table.inputs[Int(t.id.index)].first { $0.source == a.id.index }
        #expect(edge?.seenVersion == graph.table.versions[Int(a.id.index)])
    }

    private final class Asked { var runs = 0; var values: [Bool] = [] }

    /// Probe `sv1` (native, Debug = Release): an edge made by an external read, the reader runs again without reading that source,
    /// and later runs again for another reason. Native cleared the edge's changed bit when the first run ended, so the reader's own
    /// `changedValue(of:)` in the third run is `false`. The engine keeps the edge version stale (the unread edge survives with `changed`
    /// cleared but `seenVersion` behind) and reports `true`.
    @Test func anEdgeKeptWithoutBeingReadIsNotChangedInTheNextRun() {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10)
        let box = Asked()
        let t = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            box.runs += 1; _ = b.value
            if box.runs == 3 { box.values.append(c.changedValue(of: a).changed) }
            c.value = box.runs
        }
        _ = graph.value(of: t)
        _ = graph.inputValue(of: a, for: t.erased)
        graph.setValue(2, for: a); _ = graph.value(of: t)
        graph.setValue(11, for: b); _ = graph.value(of: t)
        #expect(box.runs == 3)
        #expect(box.values == [false])
    }

    /// Probe `sv2` (native): an external read that creates the edge while the reader is dirty flags it as changed (native
    /// `Graph::add_input` copies the dirty bit of the reader), so the reader's `changedValue(of:)` in its next run is `true`.
    /// `Graph.addInput` already does this; `Graph.inputValue` does not.
    @Test func anEdgeMadeByAnExternalReadOfADirtyReaderIsChanged() {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10)
        let box = Asked()
        let t = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            box.runs += 1; _ = b.value
            if box.runs == 2 { box.values.append(c.changedValue(of: a).changed) }
            c.value = box.runs
        }
        _ = graph.value(of: t)
        graph.setValue(11, for: b)
        _ = graph.inputValue(of: a, for: t.erased)
        _ = graph.value(of: t)
        #expect(box.runs == 2)
        #expect(box.values == [true])
    }
}
