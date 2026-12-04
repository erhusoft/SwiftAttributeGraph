import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Writing an attribute from inside a rule body while the graph updates.
///
/// Native `AG::Graph::value_set` (15.8.3, `0x1b1a56d78`) first stops with `can only set initial value of computed attributes` when the
/// node has an input edge and a value. Then, only when the update running on this thread belongs to the same graph (the same storage,
/// shared handles included), its `.cold.1` (`0x1b1a7e254`) stops with `setting value during update` when the node has an output edge
/// (`+0x14 > 0x1f`) or is on the update stack (bits `0xc0` of `+0`). Any other write goes through.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes, `setValue`, `value` and `wrappedValue`
/// setters equal) in `tools/GraphContinuationProbe/Results/WriteParity-2026-12-03` (`out-base/*.native.txt`). Each case runs in its own
/// process: a stop is the expected result of some, and the red state of the others.
@Suite struct WriteDuringUpdateTests {
    final class Log { var result: Bool?; var runs = 0 }
    struct Writes: Rule {
        var source: Attribute<Int>; let target: Attribute<Int>; let written: Int; let readFirst: Bool; let log: Log
        var value: Int {
            let s = source.value
            if readFirst { _ = target.value }
            log.result = target.setValue(written)
            return s
        }
    }
    struct Reader: Rule { var source: Attribute<Int>; let log: Log; var value: Int { log.runs += 1; return source.value } }
    struct Seven: Rule { let log: Log; var value: Int { log.runs += 1; return 7 } }
    struct Doubler: Rule { var source: Attribute<Int>; var value: Int { source.value * 2 } }

    /// Keeps a graph alive for the rest of the process: the engine's subgraph does not retain its graph.
    nonisolated(unsafe) static var graphs: [Graph] = []
    static func kept(_ graph: Graph) -> Graph { graphs.append(graph); return graph }

    /// Makes a rule in `subgraph` that writes `value` into `target` while it runs, runs it, and returns what the write returned.
    static func writeDuringUpdate(_ target: Attribute<Int>, _ value: Int = 101, readFirst: Bool = false, in subgraph: Subgraph) -> Bool? {
        let log = Log()
        let rule = subgraph.apply {
            Attribute(Writes(source: Attribute(value: 1), target: target, written: value, readFirst: readFirst, log: log))
        }
        _ = rule.value
        return log.result
    }

    // MARK: - Written: no output edge and not on the update stack

    /// `uNoReader`: an input nothing reads is written (`w=T`, then 101).
    @Test func inputWithoutReadersIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) == true)
            precondition(target.value == 101)
        }
    }

    /// `uEqualNoReader`: the same with the value it holds (`w=F`).
    @Test func equalWriteWithoutReadersReturnsFalse() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 101) }
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) == false)
            precondition(target.value == 101)
        }
    }

    /// `uTypeNoReader`: an input made with `Attribute(type:)`, without a value, is given one.
    @Test func typeInputWithoutReadersIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target: Attribute<Int> = sub.apply { Attribute(type: Int.self) }
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) == true)
            precondition(target.value == 101)
        }
    }

    /// `uRuleNotRun`: a rule that never ran is given a value; its next read still runs it (6) and the state is 88.
    @Test func ruleThatNeverRanIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(Doubler(source: Attribute(value: 3))) }
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, 50, in: sub) == true)
            precondition(target.value == 6)
            precondition(target.valueState.rawValue == 88)
        }
    }

    /// `uRuleRanNoInputs`: a rule without inputs that ran and that nothing reads is written (its value is COVERAGE #21).
    @Test func ruleWithoutInputsOrReadersIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let log = Log()
            let target = sub.apply { Attribute(Seven(log: log)) }
            _ = target.value
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, 50, in: sub) == true)
        }
    }

    /// `uSharedNoReader`: an input nothing reads, in a graph that shares the running one's storage.
    @Test func sharedGraphInputWithoutReadersIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let shared = WriteDuringUpdateTests.kept(Graph(shared: graph))
            let other = Subgraph(graph: shared)
            let target = other.apply { Attribute(value: 0) }
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) == true)
            precondition(target.value == 101)
        }
    }

    /// `uOtherGraph`: a read input of an independent graph is written, and its reader runs again (`ec=2`).
    @Test func readInputOfAnotherGraphIsWritten() async {
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let otherGraph = WriteDuringUpdateTests.kept(Graph())
            let other = Subgraph(graph: otherGraph)
            let target = other.apply { Attribute(value: 0) }
            let log = Log()
            let reader = other.apply { Attribute(Reader(source: target, log: log)) }
            _ = reader.value
            precondition(WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) == true)
            precondition(target.value == 101)
            _ = reader.value
            precondition(log.runs == 2)
        }
    }

    /// `uWithoutUpdate`: inside `Graph.withoutUpdate` a read input is written, and its reader runs again (`ec=2`).
    @Test func readInputIsWrittenWithoutUpdate() async {
        struct WritesWithoutUpdate: Rule {
            var source: Attribute<Int>; let target: Attribute<Int>; let log: Log
            var value: Int { let s = source.value; log.result = Graph.withoutUpdate { target.setValue(101) }; return s }
        }
        await #expect(processExitsWith: .success) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            let log = Log(), readerLog = Log()
            let reader = sub.apply { Attribute(Reader(source: target, log: readerLog)) }
            _ = reader.value
            let rule = sub.apply { Attribute(WritesWithoutUpdate(source: Attribute(value: 1), target: target, log: log)) }
            _ = rule.value
            precondition(log.result == true && target.value == 101)
            _ = reader.value
            precondition(readerLog.runs == 2)
        }
    }

    struct Pair { var a: Int; var b: Int }
    struct WritesPair: Rule {
        var source: Attribute<Int>; let target: Attribute<Pair>; let log: Log
        var value: Int { let s = source.value; log.result = target.setValue(Pair(a: 5, b: 6)); return s }
    }
    /// Makes an input `Pair`, lets `prepare` make offset attributes of it, then writes it from a rule body.
    static func writePairDuringUpdate(_ prepare: (Attribute<Pair>, Subgraph) -> Void) -> Bool? {
        let sub = Subgraph(graph: kept(Graph()))
        let pair = sub.apply { Attribute(value: Pair(a: 1, b: 2)) }
        prepare(pair, sub)
        let log = Log()
        let rule = sub.apply { Attribute(WritesPair(source: Attribute(value: 1), target: pair, log: log)) }
        _ = rule.value
        precondition(pair.value.a == 5 && pair.value.b == 6)
        return log.result
    }

    /// `uOffsetUnread`: an offset attribute that was made and never read leaves the input without readers.
    @Test func inputWithAnUnreadOffsetIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(WriteDuringUpdateTests.writePairDuringUpdate { pair, sub in _ = sub.apply { pair[keyPath: \.b] } } == true)
        }
    }

    // MARK: - Stopped: an output edge, or on the update stack

    /// `uOffsetReader`: a rule read an offset attribute of the input.
    @Test func inputWithAnOffsetReadByARuleStops() async {
        await #expect(processExitsWith: .failure) {
            _ = WriteDuringUpdateTests.writePairDuringUpdate { pair, sub in
                let b = sub.apply { pair[keyPath: \.b] }
                _ = sub.apply { Attribute(Reader(source: b, log: Log())) }.value
            }
        }
    }

    /// `uReader`: an input another rule read has an output edge.
    @Test func inputWithAReaderStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            let reader = sub.apply { Attribute(Reader(source: target, log: Log())) }
            _ = reader.value
            _ = WriteDuringUpdateTests.writeDuringUpdate(target, in: sub)
        }
    }

    /// `uReadFirst`: the running rule read the input earlier in its body, which gave the input an output edge.
    @Test func inputReadEarlierBySameRuleStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            _ = WriteDuringUpdateTests.writeDuringUpdate(target, readFirst: true, in: sub)
        }
    }

    /// `uIndirectNoReader`: an `IndirectAttribute` pointing at the input, read by nobody, is enough.
    @Test func inputUnderAnIndirectAttributeStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            let indirect = sub.apply { IndirectAttribute(source: target) }
            withExtendedLifetime(indirect) { _ = WriteDuringUpdateTests.writeDuringUpdate(target, in: sub) }
        }
    }

    /// `uReaderViaIndirect`: a rule read the input through an `IndirectAttribute`.
    @Test func inputReadThroughAnIndirectAttributeStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(value: 0) }
            let indirect = sub.apply { IndirectAttribute(source: target) }
            let reader = sub.apply { Attribute(Reader(source: indirect.projectedValue, log: Log())) }
            _ = reader.value
            _ = WriteDuringUpdateTests.writeDuringUpdate(target, in: sub)
        }
    }

    /// `uSelf`: a rule writing itself while it runs is on the update stack.
    @Test func ruleWritingItselfStops() async {
        final class Box { var attribute: Attribute<Int>? }
        struct WritesItself: Rule { let box: Box; var value: Int { _ = box.attribute!.setValue(50); return 1 } }
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let box = Box()
            let rule = sub.apply { Attribute(WritesItself(box: box)) }
            box.attribute = rule
            _ = rule.value
        }
    }

    /// `uRuleRanNoInputsObserved`: a rule without inputs that another rule read has an output edge.
    @Test func ruleWithAReaderStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let target = sub.apply { Attribute(Seven(log: Log())) }
            let reader = sub.apply { Attribute(Reader(source: target, log: Log())) }
            _ = reader.value
            _ = WriteDuringUpdateTests.writeDuringUpdate(target, 50, in: sub)
        }
    }

    /// `uSharedReader`: a read input of a graph that shares the running one's storage: the same native graph.
    @Test func sharedGraphInputWithAReaderStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = WriteDuringUpdateTests.kept(Graph())
            let sub = Subgraph(graph: graph)
            let shared = WriteDuringUpdateTests.kept(Graph(shared: graph))
            let other = Subgraph(graph: shared)
            let target = other.apply { Attribute(value: 0) }
            let reader = other.apply { Attribute(Reader(source: target, log: Log())) }
            _ = reader.value
            _ = WriteDuringUpdateTests.writeDuringUpdate(target, in: sub)
        }
    }
}
