import Testing
@testable import SwiftAttributeGraph

/// `AGAttribute.updateValue(self:)` and `AGAttribute.invalidateValue(self:)`. Same behaviour as the graph operations they
/// wrap, which the oracle already measures (`prefetch`, `invalidate-in-rule`).
@Suite struct AttributeValueActionsTests {
    @Test func invalidateValueMakesTheRuleRunAgainOnItsNextRead() {
        let graph = Graph()
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return 5 }
        _ = graph.value(of: rule)
        rule.invalidateValue()
        _ = graph.value(of: rule)
        #expect(runs == 2)
    }

    @Test func updateValueRunsADirtyRuleNow() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var runs = 0
        let rule = graph.makeRule { () -> Int in runs += 1; return graph.value(of: source) + 1 }
        _ = graph.value(of: rule)
        graph.setValue(2, for: source)
        rule.updateValue()
        #expect(runs == 2)
    }

    @Test func updateValueOnIndirectDirtyRuleStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: 1)
                let rule = graph.makeRule { source.value + 10 }
                let indirect = IndirectAttribute(source: rule)
                _ = indirect.value
                source.setValue(10)
                indirect.projectedValue.updateValue()
            }
        }
    }

    @Test func updateValueOnIndirectInputStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: 7)
                let indirect = IndirectAttribute(source: source)
                indirect.projectedValue.updateValue()
            }
        }
    }

    @Test func graphUpdateValueOnIndirectStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: 7)
                let indirect = IndirectAttribute(source: source)
                graph.updateValue(of: indirect.projectedValue)
            }
        }
    }

    @Test func prefetchValueOnIndirectDirtyRuleStillUpdatesSource() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var runs = 0
        sub.apply {
            let source = Attribute(value: 1)
            let rule = graph.makeRule { () -> Int in
                runs += 1
                return source.value + 10
            }
            let indirect = IndirectAttribute(source: rule)
            #expect(indirect.value == 11)
            #expect(runs == 1)
            source.setValue(10)
            indirect.projectedValue.prefetchValue()
            #expect(runs == 2)
            #expect(indirect.value == 20)
            #expect(runs == 2)
        }
    }

    @Test func updateValueOnTypedUnsafeOffsetStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            struct Pair { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: Pair(first: 7, second: 9))
                let offset = source.unsafeOffset(at: 0, as: Int.self)
                offset.updateValue()
            }
        }
    }

    @Test func updateValueOnErasedUnsafeOffsetStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            struct Pair { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: Pair(first: 7, second: 9))
                let offset = source.identifier.unsafeOffset(at: 0)
                graph.updateValue(of: offset)
            }
        }
    }

    @Test func updateValueOnOffsetIndirectAndOffsetFieldStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            struct Pair: BitwiseCopyable { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: Pair(first: 7, second: 9))
                let offsetIndirect = graph.makeOffsetIndirect(of: source, offset: 0, size: MemoryLayout<Int>.size)
                offsetIndirect.updateValue()
            }
        }
        await #expect(processExitsWith: .failure) {
            struct Pair: BitwiseCopyable { var first: Int; var second: Int }
            let graph = Graph()
            let sub = Subgraph(graph: graph)
            sub.apply {
                let source = Attribute(value: Pair(first: 7, second: 9))
                let offsetField = graph.makeOffsetFieldAttribute(of: source, keyPath: \.first)
                offsetField.updateValue()
            }
        }
    }

    @Test func prefetchValueOnTypedUnsafeOffsetDirtyRuleStillUpdatesSource() {
        struct Pair { var first: Int; var second: Int }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var runs = 0
        sub.apply {
            let source = Attribute(value: 1)
            let rule = graph.makeRule { () -> Pair in
                runs += 1
                return Pair(first: source.value + 10, second: source.value + 20)
            }
            let offset = rule.unsafeOffset(at: 0, as: Int.self)
            #expect(offset.value == 11)
            #expect(runs == 1)
            source.setValue(10)
            offset.prefetchValue()
            #expect(runs == 2)
            #expect(offset.value == 20)
            #expect(runs == 2)
        }
    }
}
