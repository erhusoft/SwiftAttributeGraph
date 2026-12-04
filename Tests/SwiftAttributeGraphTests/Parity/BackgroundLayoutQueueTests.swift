import Foundation
import Testing
@testable import SwiftAttributeGraph

/// `SAG_BACKGROUND_LAYOUTS=1` (engine only): comparison layouts are built on a background queue as native builds them, instead of being
/// published right after their miss.
///
/// Native `TypeDescriptorCache::fetch` (15.8.3 `0x1b1a62c90`), on a miss with asynchronous layouts:
/// - records the entry as pending (an empty slot in the table) and queues the type;
/// - when the queue is not running, starts `drain_queue` with `dispatch_async_f` on `dispatch_get_global_queue(-2, 0)` (`0x1b1a62db0`,
///   `0x1b1a62dd0`);
/// - returns no layout, so the write compares bytes until `drain_queue` publishes it.
///
/// A pending entry is found by the lookup and returns no layout, synchronous or not: only a missing entry is built at once. Read in C,
/// not measured. When native's queue runs is not deterministic (`tools/GraphContinuationProbe/Results/ValuesTrace-2026-12-03`), so these
/// tests hold the engine's queue while they check the pending window and wait for it before they check the published layout. Each test
/// runs in a process of its own, where the switch is read for the first time.
@Suite struct BackgroundLayoutQueueTests {
    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call
    @inline(never) static func text(_ count: Int) -> String { String(repeating: "s", count: count) }  // new storage on every call

    static func changes<V>(_ graph: Graph, _ input: Attribute<V>, _ value: V) -> Bool {
        let before = graph.version(of: input.id)
        graph.setValue(value, for: input)
        return graph.version(of: input.id) != before
    }

    static func holdQueue() -> DispatchSemaphore {
        setenv("SAG_BACKGROUND_LAYOUTS", "1", 1)
        let gate = DispatchSemaphore(value: 0)
        ComparisonLayoutCache.holdBackgroundQueueForTesting = gate
        return gate
    }

    static func release(_ gate: DispatchSemaphore) {
        gate.signal()
        ComparisonLayoutCache.shared.waitForBackgroundLayouts()
    }

    @Test func aWriteComparesBytesWhileItsTypeIsQueued() async {
        await #expect(processExitsWith: .success) {
            let gate = BackgroundLayoutQueueTests.holdQueue()
            let graph = Graph()
            let array = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: BackgroundLayoutQueueTests.fresh(2)) }
            for write in 1...3 {
                precondition(BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                             "write \(write) while queued compares the buffer")
            }
            BackgroundLayoutQueueTests.release(gate)
            precondition(!BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "once published the write uses ==")
        }
    }

    @Test func aPendingEntryHasNoLayoutEvenWhenAskedSynchronously() async {
        await #expect(processExitsWith: .success) {
            struct Pending: Equatable { var a: [Int] }
            let gate = BackgroundLayoutQueueTests.holdQueue()
            precondition(PrefetchCompareValuesTests.prefetch(Pending.self, 0x3) == .none, "the miss queues the type")
            precondition(PrefetchCompareValuesTests.prefetch(Pending.self, 0x303) == .none, "a pending entry has no layout")
            BackgroundLayoutQueueTests.release(gate)
            precondition(PrefetchCompareValuesTests.prefetch(Pending.self, 0x3) == .layout, "the queue published it")
        }
    }

    @Test func anOffsetEdgeComparesBytesWhileItsSourceTypeIsQueued() async {
        await #expect(processExitsWith: .success) {
            struct Labeled { var name: String; var count: Int }
            final class Runs { var n = 0 }
            struct Reader: Rule { var source: Attribute<String>; let runs: Runs; var value: Int { runs.n += 1; _ = source.value; return runs.n } }
            let gate = BackgroundLayoutQueueTests.holdQueue()
            let graph = Graph()
            let sub = graph.makeSubgraph()
            let runs = Runs()
            let (source, reader) = graph.withCurrent(sub) {
                let source = Attribute(value: Labeled(name: BackgroundLayoutQueueTests.text(40), count: 0))
                return (source, Attribute(Reader(source: source.unsafeOffset(at: 0, as: String.self), runs: runs)))
            }
            _ = reader.value
            for count in 1...2 {
                graph.setValue(Labeled(name: BackgroundLayoutQueueTests.text(40), count: count), for: source)
                _ = reader.value
            }
            precondition(runs.n == 3, "while queued the edge compares the bytes of the field: \(runs.n)")
            BackgroundLayoutQueueTests.release(gate)
            graph.setValue(Labeled(name: BackgroundLayoutQueueTests.text(40), count: 3), for: source)
            _ = reader.value
            precondition(runs.n == 3, "once published the edge compares the field with ==: \(runs.n)")
        }
    }

    // MARK: - `AG_PREFETCH_LAYOUTS`: the layout is asked for when the attribute type is interned

    // Native `Graph::intern_type` (15.8.3 `0x1b1a5428c`, 15.7.9 C `0x18a87b694`), for a type new to the graph, reads `AG_PREFETCH_LAYOUTS`
    // once per process (`getenv`, `atoi != 0`; `$_0` `0x1b1a5457c`) and, when it is set and the type holds no layout yet (`+0x30`), calls
    // `LayoutDescriptor::fetch(value type, flags & 3, -1)` (`0x1b1a54370`) and keeps the result in `+0x30`. `flags & 3` is the low byte
    // `value_set_internal` and `_AGGraphSetOutputValue` use, so the entry is the one the first write asks for. Read, not measured here:
    // the matrix of `Results/ValuesColdLayout-2026-12-03/probes` measured native's first write warm only sometimes with the variable.

    static func holdQueuePrefetching() -> DispatchSemaphore {
        setenv("AG_PREFETCH_LAYOUTS", "1", 1)
        return holdQueue()
    }

    @Test func creatingAnInputQueuesTheLayoutItsFirstWriteAsksFor() async {
        await #expect(processExitsWith: .success) {
            let gate = BackgroundLayoutQueueTests.holdQueuePrefetching()
            let graph = Graph()
            let array = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: BackgroundLayoutQueueTests.fresh(2)) }
            precondition(PrefetchCompareValuesTests.prefetch([Int].self, 0x303) == .none, "creation left the entry pending")
            precondition(BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "the first write while queued compares the buffer")
            BackgroundLayoutQueueTests.release(gate)
            precondition(!BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "once published the write uses ==")
        }
    }

    @Test func aLayoutBuiltBeforeTheFirstWriteIsUsedByIt() async {
        await #expect(processExitsWith: .success) {
            let gate = BackgroundLayoutQueueTests.holdQueuePrefetching()
            let graph = Graph()
            let array = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: BackgroundLayoutQueueTests.fresh(2)) }
            BackgroundLayoutQueueTests.release(gate)
            precondition(!BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "the first write finds the layout built from creation and uses ==")
        }
    }

    @Test func aRuleIsPrefetchedInItsOwnMode() async {
        await #expect(processExitsWith: .success) {
            struct Wrapped: Equatable { var a: [Int] }
            struct Producer: Rule { var trigger: Attribute<Int>; var value: Wrapped { Wrapped(a: BackgroundLayoutQueueTests.fresh(trigger.value)) } }
            let gate = BackgroundLayoutQueueTests.holdQueuePrefetching()
            let graph = Graph()
            graph.withCurrent(graph.makeSubgraph()) { _ = Attribute(Producer(trigger: Attribute(value: 2))) }
            precondition(PrefetchCompareValuesTests.prefetch(Wrapped.self, 0x302) == .none, "mode 2, the rule's, is pending")
            precondition(PrefetchCompareValuesTests.prefetch(Wrapped.self, 0x303) == .layout, "mode 3 was not asked for: built at once")
            BackgroundLayoutQueueTests.release(gate)
        }
    }

    @Test func withoutPrefetchingCreationQueuesNothing() async {
        await #expect(processExitsWith: .success) {
            let gate = BackgroundLayoutQueueTests.holdQueue()
            let graph = Graph()
            let array = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: BackgroundLayoutQueueTests.fresh(2)) }
            BackgroundLayoutQueueTests.release(gate)
            precondition(BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "the first write still misses and compares the buffer")
        }
    }

    @Test func prefetchingWithoutTheBackgroundQueueKeepsTheDeterministicModel() async {
        await #expect(processExitsWith: .success) {
            setenv("AG_PREFETCH_LAYOUTS", "1", 1)
            let graph = Graph()
            let array = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: BackgroundLayoutQueueTests.fresh(2)) }
            precondition(BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "the first write misses and compares the buffer, as before")
            precondition(!BackgroundLayoutQueueTests.changes(graph, array, BackgroundLayoutQueueTests.fresh(2)),
                         "the next one uses ==")
        }
    }
}
