import Testing
@testable import SwiftAttributeGraph

/// `_AGGraphHasValue` (`0x1b1a6d7a0`, macOS 15.8.3) tests the low two bits of the identifier (`tst w0,#3`) and stops the program through
/// `AG::precondition_failure` (`0x1b1a6d810`) for a non-direct one: the identifier of an indirect attribute or of an offset attribute.
/// Measured natively with the probe `cancelind hasvalue-indirect`: `hasValue` on `IndirectAttribute.projectedValue` aborts (`rc=134`),
/// on `IndirectAttribute.source` it answers.
@Suite struct HasValueNonDirectTests {
    private struct Pair: BitwiseCopyable { var first: Int; var second: Int }

    @Test func directAttributesAnswer() {
        let graph = Graph()
        let input = graph.makeInput(1)
        let rule = graph.makeRule { input.value + 1 }
        #expect(graph.hasValue(of: input))
        #expect(!graph.hasValue(of: rule))
        #expect(input.hasValue)
        #expect(!rule.hasValue)
        _ = rule.value
        #expect(graph.hasValue(of: rule))
    }

    @Test func theSourceOfAnIndirectAnswersLikeTheNativeSourceAccessor() {
        let graph = Graph()
        let rule = graph.makeRule { 1 }
        let indirect = graph.makeIndirect(rule)
        #expect(!graph.hasValue(of: graph.source(of: indirect)))
        _ = indirect.value
        #expect(graph.hasValue(of: graph.source(of: indirect)))
    }

    @Test func indirectIdentifierStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let rule = graph.makeRule { 1 }
            let indirect = graph.makeIndirect(rule)
            _ = graph.hasValue(of: indirect)
        }
    }

    @Test func anyAttributeAccessorOnAnIndirectStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let input = graph.makeInput(1)
            let indirect = graph.makeIndirect(input)
            _ = indirect.hasValue
        }
    }

    @Test func offsetIdentifiersStopTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let source = graph.makeInput(Pair(first: 1, second: 2))
            let offset = graph.makeOffsetIndirect(of: source, offset: 8, size: 8)
            _ = graph.hasValue(of: offset)
        }
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let source = graph.makeInput(Pair(first: 1, second: 2))
            let field = graph.makeOffsetFieldAttribute(of: source, keyPath: \.second)
            _ = graph.hasValue(of: field)
        }
    }
}
