import Testing
@testable import SwiftAttributeGraph

/// Native `mark_changed` (`0x1b1a4d4dc`) compares the `(offset, size)` range of an offset edge whenever a value is stored,
/// also the value a rule just computed (probe `offsrc rule`): readers of a projection of a rule's value rerun when the
/// projected bytes change and only then.
@Suite struct OffsetRuleSourceTests {
    private struct Pair: BitwiseCopyable { var first: Int; var second: Int }

    private enum ReaderKind: CaseIterable { case body, addInput }
    private enum ProjectionKind: CaseIterable { case field, range }

    @Test(arguments: ReaderKind.allCases, ProjectionKind.allCases)
    private func readerOfProjectionOfRuleRerunsOnlyWhenProjectedBytesChange(reader kind: ReaderKind, projection: ProjectionKind) {
        let graph = Graph()
        let first = graph.makeInput(1)
        let second = graph.makeInput(1)
        let source = graph.makeRule { Pair(first: first.value, second: second.value) }
        _ = source.value
        let projected: AnyAttribute
        switch projection {
        case .field: projected = graph.makeOffsetFieldAttribute(of: source, keyPath: \.first).erased
        case .range: projected = graph.makeOffsetIndirect(of: source, offset: 0, size: MemoryLayout<Int>.size).erased
        }
        var runs = 0
        let consumer: Attribute<Int>
        switch kind {
        case .body:
            switch projection {
            case .field:
                let field = Attribute<Int>(id: projected.id)
                consumer = graph.makeRule { runs += 1; return field.value }
            case .range:
                let whole = Attribute<Pair>(id: projected.id)
                consumer = graph.makeRule { runs += 1; return whole.value.first }
            }
        case .addInput:
            consumer = graph.makeRule { runs += 1; return 42 }
        }
        _ = consumer.value
        if kind == .addInput { consumer.erased.addInput(projected, options: [], token: 0) }
        #expect(runs == 1)

        second.setValue(2)
        _ = source.value
        _ = consumer.value
        #expect(runs == 1)

        first.setValue(5)
        _ = source.value
        _ = consumer.value
        #expect(runs == 2)
    }

    private enum SourceKind: CaseIterable { case input, rule }

    /// Native `propagate_dirty` (`0x1b1a4d86c`) dirties the readers of an offset projection on any write to the source,
    /// whatever the range: the range only decides, when the reader is verified, whether it runs (`mark_changed`,
    /// `0x1b1a4d4dc`). `value_state` (`0x1b1a568a0`) reports the state of the terminal node for the projection.
    /// Probes `offmix` and `offstate`, macOS 15.8.3.
    @Test(arguments: SourceKind.allCases, [true, false])
    private func writeDirtiesReadersOfProjectionAndConsumersDecideByRange(source kind: SourceKind, inside: Bool) {
        let graph = Graph()
        let first = graph.makeInput(1)
        let second = graph.makeInput(1)
        let pair: Attribute<Pair>
        switch kind {
        case .input: pair = graph.makeInput(Pair(first: 1, second: 1))
        case .rule: pair = graph.makeRule { Pair(first: first.value, second: second.value) }
        }
        _ = pair.value
        let field = graph.makeOffsetFieldAttribute(of: pair, keyPath: \.first)
        var bodyRuns = 0
        var joinedRuns = 0
        let body = graph.makeRule { bodyRuns += 1; return field.value }
        let joined = graph.makeRule { joinedRuns += 1; return 42 }
        _ = body.value
        _ = joined.value
        joined.erased.addInput(field.erased, options: [], token: 0)

        let newPair = Pair(first: inside ? 5 : 1, second: inside ? 1 : 5)
        switch kind {
        case .input: pair.setValue(newPair)
        case .rule: first.setValue(newPair.first); second.setValue(newPair.second)
        }
        #expect(graph.table.state[Int(body.id.index)] & NodeState.dirty != 0)
        #expect(graph.table.state[Int(joined.id.index)] & NodeState.dirty != 0)
        #expect(field.valueState == pair.valueState)

        #expect(joined.value == 42)
        #expect(body.value == (inside ? 5 : 1))
        #expect(joinedRuns == (inside ? 2 : 1))
        #expect(bodyRuns == (inside ? 2 : 1))
    }
}
