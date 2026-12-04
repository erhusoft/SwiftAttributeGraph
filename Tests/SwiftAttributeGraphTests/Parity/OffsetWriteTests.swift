import Foundation
import Testing
@testable import SwiftAttributeGraph

/// Offset attributes and writes to their source from a rule body (COVERAGE #22).
///
/// Native `AG::Graph::add_indirect_attribute` (15.7.9 C `0x18a8784b4`) adds an input dependency, an output edge on the source, only for
/// a mutable indirect attribute (`create_indirect_attribute`, the `IndirectAttribute` path). The offset paths (`_AGGraphCreateOffsetAttribute`,
/// `…2`, `…3`) pass `false`, so an offset attribute never gives its source an output edge, and reading it outside a rule adds none either. A rule
/// that reads an offset gets an edge to the source the offset resolves to. So `value_set` (`.cold.1`) writes the source of an offset that was
/// only read outside rules, and stops once a rule read it.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes) in
/// `tools/GraphContinuationProbe/Results/OffsetParity-2026-12-03` (`out-base/*.native.txt`).
@Suite struct OffsetWriteTests {
    struct Inner { var x: Int; var y: Int }
    struct Pair { var a: Int; var b: Int; var inner: Inner; var sum: Int { a + b } }
    final class Log { var result: Bool? }
    struct WritesPair: Rule {
        var source: Attribute<Int>; let target: Attribute<Pair>; let log: Log
        var value: Int { let s = source.value; log.result = target.setValue(Pair(a: 5, b: 6, inner: Inner(x: 7, y: 8))); return s }
    }
    struct Reader<T>: Rule { var source: Attribute<T>; var value: Int { _ = source.value; return 1 } }

    /// Makes the source in a graph kept for the process, lets `prepare` make offsets of it, then writes it from a rule body. Returns what the
    /// write returned; the new value is checked.
    static func writeDuringUpdate(_ prepare: (Attribute<Pair>, Subgraph) -> Void) -> Bool? {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let pair = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        prepare(pair, sub)
        let log = Log()
        let rule = sub.apply { Attribute(WritesPair(source: Attribute(value: 1), target: pair, log: log)) }
        _ = rule.value
        precondition(pair.value.a == 5 && pair.value.b == 6)
        withExtendedLifetime(graph) {}
        return log.result
    }

    // MARK: - unsafeOffset(at:as:)

    /// `uoUnread`: an offset never read.
    @Test func sourceOfAnUnreadOffsetIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                _ = sub.apply { pair.unsafeOffset(at: 8, as: Int.self) }
            } == true)
        }
    }

    /// `uoRead`: an offset read outside a rule (`b=2`).
    @Test func sourceOfAnOffsetReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                precondition(sub.apply { pair.unsafeOffset(at: 8, as: Int.self) }.value == 2)
            } == true)
        }
    }

    /// `uoChainRead`: an offset of an offset read outside a rule (`y=4`).
    @Test func sourceOfAChainOfOffsetsReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                let inner = sub.apply { pair.unsafeOffset(at: 16, as: Inner.self) }
                precondition(sub.apply { inner.unsafeOffset(at: 8, as: Int.self) }.value == 4)
            } == true)
        }
    }

    /// `uoRuleRead`: a rule read the offset: the source has a reader.
    @Test func sourceOfAnOffsetReadByARuleStops() async {
        await #expect(processExitsWith: .failure) {
            _ = OffsetWriteTests.writeDuringUpdate { pair, sub in
                let b = sub.apply { pair.unsafeOffset(at: 8, as: Int.self) }
                _ = sub.apply { Attribute(Reader(source: b)) }.value
            }
        }
    }

    /// `uoOfIndirectRead`: an offset of an `IndirectAttribute`: the mutable indirect gives the source an output edge.
    @Test func sourceUnderAnIndirectWithAnOffsetStops() async {
        await #expect(processExitsWith: .failure) {
            _ = OffsetWriteTests.writeDuringUpdate { pair, sub in
                let indirect = sub.apply { IndirectAttribute(source: pair) }
                _ = sub.apply { indirect.projectedValue.unsafeOffset(at: 8, as: Int.self) }.value
            }
        }
    }

    // MARK: - subscript(keyPath:)

    /// `kpRead`, `kpNestedRead`, `kpChainRead`, `dynRead`: `[keyPath:]` on a stored property makes an offset (`kind=1`), so reading it
    /// outside a rule leaves the source without readers and the write goes through (COVERAGE #22).
    @Test func sourceOfAKeyPathProjectionReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                precondition(sub.apply { pair[keyPath: \.b] }.value == 2)
            } == true)
        }
    }

    /// `kpNestedRead`: a nested path (`x=3`).
    @Test func sourceOfANestedKeyPathProjectionReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                precondition(sub.apply { pair[keyPath: \.inner.x] }.value == 3)
            } == true)
        }
    }

    /// `kpChainRead`: a chain of projections (`y=4`).
    @Test func sourceOfAChainOfKeyPathProjectionsReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                precondition(sub.apply { pair[keyPath: \.inner][keyPath: \.y] }.value == 4)
            } == true)
        }
    }

    /// `dynRead`: dynamic member lookup.
    @Test func sourceOfADynamicMemberProjectionReadOutsideARuleIsWritten() async {
        await #expect(processExitsWith: .success) {
            precondition(OffsetWriteTests.writeDuringUpdate { pair, sub in
                precondition(sub.apply { pair.b }.value == 2)
            } == true)
        }
    }

    /// `kpComputedRead`: a key path to a computed property is a `Focus` rule on both sides; once read the source has a reader.
    @Test func sourceOfAComputedKeyPathReadOutsideARuleStops() async {
        await #expect(processExitsWith: .failure) {
            _ = OffsetWriteTests.writeDuringUpdate { pair, sub in _ = sub.apply { pair[keyPath: \.sum] }.value }
        }
    }
}
