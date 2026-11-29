import Testing
@testable import SwiftAttributeGraph

@Suite struct ValueStatePropagationParityTests {
    struct Producer: Rule {
        let input: Attribute<Int>
        var bias = 0
        var constant = false
        var value: Int { let value = input.value; return constant ? bias : value + bias }
    }

    /// Native state25: an explicit input edge carries the producer's propagated state bit.
    @Test func inputDependingOnARuleReportsTwentyFiveWhenDirtied() {
        let graph = Graph()
        let source = graph.makeInput(1)
        let producer = graph.makeRule(Producer(input: source))
        let consumer = graph.makeInput(7)
        _ = producer.value
        consumer.addInput(producer, token: 0)
        #expect(consumer.valueState.rawValue == 8)
        graph.setValue(2, for: source)
        #expect(consumer.valueState.rawValue == 25)
        #expect(consumer.value == 7)
    }

    /// Native state8: marking an already dirty producer pending does not dirty its readers again.
    @Test func mutatingAnAlreadyDirtyProducerLeavesItsCleanInputReaderAlone() {
        let graph = Graph()
        let source = graph.makeInput(1)
        let producer = graph.makeRule(Producer(input: source))
        let consumer = graph.makeInput(7)
        consumer.addInput(producer, token: 0)
        producer.mutateBody(as: Producer.self, invalidating: true) { $0.bias += 1 }
        #expect(consumer.valueState.rawValue == 8)
        #expect(producer.valueState.rawValue == 211)
    }

    /// Native state89: evaluating an unchanged producer does not settle an unread consumer.
    @Test func unchangedProducerLeavesItsConsumerDirtyUntilRead() {
        let graph = Graph()
        let source = graph.makeInput(1)
        let producer = graph.makeRule(Producer(input: source, bias: 5, constant: true))
        let consumer = graph.makeRule(Producer(input: producer))
        #expect(consumer.value == 5)
        graph.setValue(2, for: source)
        #expect(consumer.valueState.rawValue == 89)
        #expect(producer.value == 5)
        #expect(consumer.valueState.rawValue == 89)
        #expect(consumer.value == 5)
    }
    @Test func propagatedStateAcrossTwentyThousandInputEdgesIsIterative() {
        let graph = Graph()
        let scope = graph.makeSubgraph()
        graph.withCurrent(scope) {
            let source = graph.makeInput(1)
            let producer = graph.makeRule(Producer(input: source))
            _ = producer.value
            var previous = producer
            for _ in 0..<20_000 {
                let next = graph.makeInput(7)
                next.addInput(previous, token: 0)
                previous = next
            }
            graph.setValue(2, for: source)
            #expect(previous.valueState.rawValue == 25)
        }
        scope.invalidate()
        #expect(graph.nodeCount == 0)
    }

    @Test func explicitlyInvalidatingAnAlreadyDirtyProducerStillPropagates() {
        let graph = Graph()
        let producer = graph.makeRule(Producer(input: graph.makeInput(1)))
        let consumer = graph.makeInput(7)
        consumer.addInput(producer, token: 0)
        producer.invalidateValue()
        #expect(consumer.valueState.rawValue == 25)
    }

}
