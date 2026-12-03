import Testing
@testable import SwiftAttributeGraph

/// The range an edge compares belongs to the indirect node the consumer reads, not to an offset further down the chain:
/// `AG::Graph::add_indirect_attribute` (`0x1b1a55858`) stores the accumulated offset and the node's own size (`0xffff` when
/// none was stated) and `compare_edge_values` (`0x1b1a65b44`) uses them (size 0 never changes, no size always changes).
/// `AGGraphCreateIndirectAttribute2` (and the Swift `IndirectAttribute(source:)`, `0x1b1a79268`) states the size, the plain
/// `AGGraphCreateIndirectAttribute` does not. Every row of `expectedRuns` was measured natively with the probe `szprobe`
/// (macOS 15.8.3): the number of runs of a consumer of the projection after changing only `a`, only `b` or only `c`.
@Suite struct IndirectDeclaredSizeTests {
    private struct Tri: BitwiseCopyable { var a: Int; var b: Int; var c: Int }

    /// (case, runs after changing a, b, c)
    private static let expectedRuns: [(spec: String, runs: [Int])] = [
        ("off88-ind", [2, 2, 2]), ("off80-ind", [2, 2, 2]), ("off816-ind", [2, 2, 2]),
        ("off816-ind2s8", [1, 2, 1]), ("off80-ind2s8", [1, 2, 1]), ("off88-ind2s0", [1, 1, 1]), ("off88-ind2s8", [1, 2, 1]),
        ("dir-ind", [2, 2, 2]), ("dir-ind2s24", [2, 2, 2]), ("dir-ind2s8", [2, 1, 1]), ("dir-ind2s0", [1, 1, 1]),
    ]

    @Test(arguments: expectedRuns.map(\.spec), [0, 1, 2])
    private func consumerRunsOnlyWhenTheRangeOfItsOwnIndirectChanges(spec: String, changed: Int) {
        let graph = Graph()
        let source = graph.makeInput(Tri(a: 1, b: 10, c: 100))
        var projected = source
        if spec.hasPrefix("off88") { projected = graph.makeOffsetIndirect(of: source, offset: 8, size: 8) }
        else if spec.hasPrefix("off80") { projected = graph.makeOffsetIndirect(of: source, offset: 8, size: 0) }
        else if spec.hasPrefix("off816") { projected = graph.makeOffsetIndirect(of: source, offset: 8, size: 16) }
        let tail = spec.split(separator: "-").last.map(String.init) ?? ""
        let indirect = tail == "ind" ? graph.makeIndirect(projected) : projected.createIndirect(size: Int(tail.dropFirst(5))!)

        var runs = 0
        let consumer = graph.makeRule { runs += 1; return indirect.value.b }
        _ = consumer.value
        var next = Tri(a: 1, b: 10, c: 100)
        switch changed { case 0: next.a = 2; case 1: next.b = 11; default: next.c = 101 }
        source.setValue(next)
        _ = consumer.value
        #expect(runs == Self.expectedRuns.first { $0.spec == spec }!.runs[changed])
    }
}
