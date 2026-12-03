import Testing
@testable import SwiftAttributeGraph

/// `AGGraphAddInput(attribute1, attribute2, options, token)` (`Graph.addInput`). Measured with the `add-input` oracle
/// scenario on macOS 15.8: after the call, changing `attribute2` dirties `attribute1` and the next read runs it again;
/// the added edge is an ordinary read, so the next run of `attribute1` drops it unless the rule reads `attribute2` again.
@Suite struct AddInputTests {
    @Test(arguments: [false, true], [false, true])
    func unprefetchedDirtyInputRunsTheConsumerWithoutUpdatingTheSource(unprefetched: Bool, typed: Bool) {
        let graph = Graph()
        let input = graph.makeInput(1)
        var sourceRuns = 0
        var consumerRuns = 0
        let source = graph.makeRule { sourceRuns += 1; return input.value > 0 }
        let consumer = graph.makeRule { consumerRuns += 1; return 42 }
        #expect(source.value)
        #expect(consumer.value == 42)

        let options: AGInputOptions = unprefetched ? .unprefetched : []
        if typed {
            consumer.addInput(source, options: options, token: 0)
        } else {
            consumer.erased.addInput(source.erased, options: options, token: 0)
        }
        input.setValue(2)
        #expect(consumer.value == 42)
        #expect(sourceRuns == (unprefetched ? 1 : 2))
        #expect(consumerRuns == (unprefetched ? 2 : 1))
    }

    @Test(arguments: [false, true])
    func addingBothOptionsChecksTheLatestFirst(unprefetchedLast: Bool) {
        let graph = Graph()
        let input = graph.makeInput(1)
        var sourceRuns = 0
        var consumerRuns = 0
        let source = graph.makeRule { sourceRuns += 1; return input.value > 0 }
        let consumer = graph.makeRule { consumerRuns += 1; return 42 }
        #expect(source.value)
        #expect(consumer.value == 42)

        consumer.addInput(source, options: unprefetchedLast ? [] : .unprefetched, token: 0)
        consumer.addInput(source, options: unprefetchedLast ? .unprefetched : [], token: 0)
        input.setValue(2)
        #expect(consumer.value == 42)
        #expect(sourceRuns == 2)
        #expect(consumerRuns == (unprefetchedLast ? 2 : 1))
    }

    private struct DirtyPair: BitwiseCopyable { var first: Int; var second: Int }

    private enum IndirectKind: CaseIterable { case indirect, offsetIndirect, offsetField }

    /// Native `add_indirect_attribute` leaves the new node clean even when its source is dirty (probe `dirty-onI-readS`):
    /// once the source is updated by a direct read, a later change still dirties the reader connected to the indirect,
    /// and the indirect's `sourceSeenVersion` follows the source version.
    @Test(arguments: IndirectKind.allCases)
    private func readerOfIndirectOverInitiallyDirtySourceSeesLaterChange(kind: IndirectKind) {
        let graph = Graph()
        let input = graph.makeInput(1)
        var sourceRuns = 0
        var readerRuns = 0
        let source = graph.makeRule { sourceRuns += 1; return DirtyPair(first: input.value * 10, second: 0) }
        #expect(graph.table.state[Int(source.id.index)] & NodeState.dirty != 0)
        let indirect: AnyAttribute
        switch kind {
        case .indirect: indirect = graph.makeIndirect(source).erased
        case .offsetIndirect: indirect = graph.makeOffsetIndirect(of: source, offset: 0, size: MemoryLayout<DirtyPair>.size).erased
        case .offsetField: indirect = graph.makeOffsetFieldAttribute(of: source, keyPath: \.first).erased
        }
        #expect(graph.table.state[Int(indirect.id.index)] & NodeState.dirty == 0)
        // Readers connected with `addInput` to an offset projection are not invalidated by the engine, unlike native
        // (probe `offadd readS-readS`): a separate divergence of the partial edge comparison, not covered here.
        if kind == .indirect {
            let reader = graph.makeRule { readerRuns += 1; return 42 }
            #expect(reader.value == 42)
            reader.erased.addInput(indirect, options: [], token: 0)
            #expect(source.value.first == 10)
            input.setValue(2)
            #expect(graph.table.state[Int(reader.id.index)] & NodeState.dirty != 0)
            #expect(reader.value == 42)
            #expect(readerRuns == 2)
            #expect(sourceRuns == 2)
        } else {
            #expect(source.value.first == 10)
            input.setValue(2)
            #expect(source.value.first == 20)
        }
        // Bring the indirect itself up to date: its remembered source version must match the source's.
        graph.update(indirect.id.index)
        let box = graph.table.box(at: indirect.id.index) as? AnyIndirectNode
        #expect(box?.sourceSeenVersion == graph.table.versions[Int(source.id.index)])
    }

    @Test func changingTheAddedInputDirtiesAndRerunsTheRule() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return 5 }
        _ = graph.value(of: rule)
        #expect(runs == 1)

        graph.addInput(rule, source)
        #expect(rule.valueState.rawValue & 0x01 == 0)

        graph.setValue(2, for: source)
        #expect(rule.valueState.rawValue & 0x01 == 1)
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func theAddedEdgeIsDroppedByTheNextRunThatDoesNotReadIt() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return 5 }
        _ = graph.value(of: rule)
        graph.addInput(rule, source)
        graph.setValue(2, for: source)
        _ = graph.value(of: rule)
        #expect(runs == 2)

        graph.setValue(3, for: source)
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func addInputOnAttributeHandleMatchesGraphMethod() {
        let graph = Graph()
        let source = graph.makeInput(10)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return 100 }
        _ = graph.value(of: rule)
        #expect(runs == 1)

        rule.addInput(source.erased)
        graph.setValue(20, for: source)
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func addInputAcrossSharedGraphsPropagatesDirtyAndInvalidationCallback() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let source = s1.apply { Attribute(value: 10) }
        var runs = 0
        let r2 = s2.apply { g2.makeRule { runs += 1; return runs * 10 } }
        let r3 = s2.apply { g2.makeRule { r2.value + 1 } }

        var invCalls = 0
        var invMatchedSource = false
        g2.onInvalidation { attr in
            invCalls += 1
            invMatchedSource = (attr == source.erased)
        }

        #expect(r3.value == 11)
        #expect(runs == 1)

        r2.addInput(source.erased)
        #expect(r2.valueState.rawValue & 0x01 == 0)

        g1.setValue(20, for: source)
        #expect(r2.valueState.rawValue & 0x01 == 1)
        #expect(invCalls == 1)
        #expect(invMatchedSource)
        #expect(r3.value == 21)
        #expect(runs == 2)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func addInputAcrossSharedGraphsSurvivesInvalidatingSourceContext() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let source = s1.apply { Attribute(value: 10) }
        var runs = 0
        let r2 = s2.apply { g2.makeRule { runs += 1; return runs * 10 } }
        #expect(r2.value == 10)

        r2.addInput(source.erased)
        g1.invalidate()

        #expect(!s1.isValid)
        #expect(s2.isValid)
        #expect(r2.value == 10)
        #expect(runs == 1)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func addInputAcrossSharedGraphsSurvivesInvalidatingConsumerContext() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let source = s1.apply { Attribute(value: 10) }
        var runs = 0
        let r2 = s2.apply { g2.makeRule { runs += 1; return runs * 10 } }
        _ = r2.value

        r2.addInput(source.erased)
        g2.invalidate()

        #expect(s1.isValid)
        #expect(!s2.isValid)
        g1.setValue(30, for: source)
        #expect(source.value == 30)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func duplicateAddInputAcrossSharedGraphsDoesNotCorruptState() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let source = s1.apply { Attribute(value: 10) }
        var runs = 0
        let r2 = s2.apply { g2.makeRule { runs += 1; return runs * 10 } }
        #expect(r2.value == 10)

        r2.addInput(source.erased)
        r2.addInput(source.erased)
        #expect(g2.table.inputs[Int(r2.id.index)].count == 1)
        #expect(g1.table.outputs[Int(source.id.index)].count == 1)

        g1.setValue(20, for: source)
        r2.addInput(source.erased)
        #expect(g2.table.inputs[Int(r2.id.index)].count == 1)
        #expect(g1.table.outputs[Int(source.id.index)].count == 1)
        #expect(r2.value == 20)
        #expect(runs == 2)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func addInputAcrossIndependentGraphsStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let g1 = Graph()
            let g3 = Graph()
            let s1 = Subgraph(graph: g1)
            let s3 = Subgraph(graph: g3)
            let source = s1.apply { Attribute(value: 10) }
            let rule = s3.apply { g3.makeRule { 1 } }
            rule.addInput(source.erased)
            withExtendedLifetime((g1, g3, s1, s3)) {}
        }
    }

    @Test func directDestinationAcceptsIndirectSourceAndPropagatesDirty() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var runs = 0
        sub.apply {
            let source = Attribute(value: 1)
            let indirect = IndirectAttribute(source: source)
            let rule = graph.makeRule { () -> Int in runs += 1; return runs }
            #expect(rule.value == 1)
            rule.addInput(indirect.projectedValue, options: [], token: 0)
            source.setValue(2)
            #expect(rule.value == 2)
            #expect(runs == 2)
        }
    }

    @Test func addInputWithIndirectDestinationStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let a = Attribute(value: 10)
                let indirect = IndirectAttribute(source: a)
                let x = Attribute(value: 1)
                indirect.projectedValue.addInput(x, options: [], token: 0)
            }
        }
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let rule = graph.makeRule { 1 }
                let indirect = IndirectAttribute(source: rule)
                let x = Attribute(value: 1)
                indirect.projectedValue.addInput(x, options: [], token: 0)
            }
        }
    }

    @Test func addInputWithOffsetDestinationsStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            struct Pair { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let pair = Attribute(value: Pair(first: 1, second: 2))
                let offset = pair.unsafeOffset(at: 0, as: Int.self)
                let x = Attribute(value: 1)
                offset.addInput(x, options: [], token: 0)
            }
        }
        await #expect(processExitsWith: .failure) {
            struct Pair { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let pair = Attribute(value: Pair(first: 1, second: 2))
                let offset = pair.identifier.unsafeOffset(at: 0)
                let x = Attribute(value: 1)
                graph.addInput(offset, x.erased)
            }
        }
        await #expect(processExitsWith: .failure) {
            struct Pair: BitwiseCopyable { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let pair = Attribute(value: Pair(first: 1, second: 2))
                let offsetIndirect = graph.makeOffsetIndirect(of: pair, offset: 0, size: MemoryLayout<Int>.size)
                let x = Attribute(value: 1)
                offsetIndirect.addInput(x, options: [], token: 0)
            }
        }
        await #expect(processExitsWith: .failure) {
            struct Pair: BitwiseCopyable { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let pair = Attribute(value: Pair(first: 1, second: 2))
                let offsetField = graph.makeOffsetFieldAttribute(of: pair, keyPath: \.first)
                let x = Attribute(value: 1)
                offsetField.addInput(x, options: [], token: 0)
            }
        }
    }
}
