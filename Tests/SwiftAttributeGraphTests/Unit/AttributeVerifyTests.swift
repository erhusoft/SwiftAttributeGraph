import Testing
@testable import SwiftAttributeGraph

/// `AGGraphVerifyType` (`Attribute.verify(type:)`). Measured on macOS 15.8 with `verify-correct-type` and `verify-wrong-type`:
/// the matching type passes; a different type aborts the process without a message. A trap cannot be tested in-process,
/// so only the matching case is a test here.
@Suite struct AttributeVerifyTests {
    @Test func theMatchingTypePasses() {
        let graph = Graph()
        let input = graph.makeInput(7)
        input.verify(type: Int.self)
        #expect(graph.value(of: input) == 7)
    }

    @Test func wrongTypeOnDirectAttributeStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let input = graph.makeInput(7)
            input.verify(type: String.self)
        }
    }

    @Test func liveIndirectAttributePassesVerifyRegardlessOfQueriedType() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        sub.apply {
            let input = Attribute(value: 7)
            let indirect = IndirectAttribute(source: input)
            input.validate()
            indirect.projectedValue.validate()
            indirect.projectedValue.verify(type: Int.self)
            indirect.projectedValue.verify(type: String.self)
            #expect(indirect.value == 7)
        }
    }

    @Test func liveOffsetAttributePassesVerifyRegardlessOfQueriedType() {
        struct Pair: BitwiseCopyable { var first: Int; var second: Int }
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        sub.apply {
            let input = Attribute(value: Pair(first: 7, second: 9))
            let typedOffset = input.unsafeOffset(at: 0, as: Int.self)
            let offsetIndirect = graph.makeOffsetIndirect(of: input, offset: 0, size: MemoryLayout<Int>.size)
            let offsetField = graph.makeOffsetFieldAttribute(of: input, keyPath: \.first)

            typedOffset.validate()
            typedOffset.verify(type: String.self)
            offsetIndirect.validate()
            offsetIndirect.verify(type: String.self)
            offsetField.validate()
            offsetField.verify(type: String.self)
            #expect(typedOffset.value == 7)
            #expect(offsetField.value == 7)
        }
    }

    @Test func writingToNonDirectAttributeIDFailsPrecondition() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            let input = graph.makeInput(7)
            let nonDirectID = AttributeID(rawValue: input.id.rawValue | 1)
            let badAttr = Attribute<Int>(id: nonDirectID)
            graph.setValue(10, for: badAttr)
        }
    }
}
