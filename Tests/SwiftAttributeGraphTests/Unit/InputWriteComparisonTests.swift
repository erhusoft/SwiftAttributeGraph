import Testing
@testable import SwiftAttributeGraph

/// What `Attribute(value:)` counts as a change when it is written, measured on native AttributeGraph 15.8.3 (`ver31`, cold and warm give
/// the same answer): the bytes of the value, whatever `==` says.
@Suite struct InputWriteComparisonTests {
    final class Counter { var runs = 0 }

    struct Reads<T>: Rule {
        let input: Attribute<T>
        let counter: Counter
        var value: Int { counter.runs += 1; _ = input.value; return counter.runs }
    }

    struct AlwaysEqual: Equatable { var x: Int; static func == (_: Self, _: Self) -> Bool { true } }
    struct NeverEqual: Equatable { var x: Int; static func == (_: Self, _: Self) -> Bool { false } }

    /// Writes `values` one by one and returns how many times the rule ran after each write (after an initial read).
    private func runs<T>(initial: T, writes: [T]) -> [Int] {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let counter = Counter()
        let input = graph.withCurrent(sg) { Attribute(value: initial) }
        let rule = graph.withCurrent(sg) { Attribute(Reads(input: input, counter: counter)) }
        _ = graph.value(of: rule)
        var result: [Int] = []
        for w in writes { graph.setValue(w, for: input); _ = graph.value(of: rule); result.append(counter.runs) }
        return result
    }

    @Test func aDoubleThatDiffersOnlyInTheSignOfZeroCountsAsChanged() {
        #expect(runs(initial: 0.0, writes: [0.0, -0.0, -0.0, 0.0, .nan, .nan, 1.5, 1.5]) == [1, 2, 2, 3, 4, 4, 5, 5])
    }

    @Test func aFloatFollowsTheSameRule() {
        #expect(runs(initial: Float(0), writes: [-0.0, -0.0, .nan, .nan]) == [2, 2, 3, 3])
    }

    @Test func anEquatableValueWithTheSameBytesDoesNotChangeEvenIfItsEqualityIsFalse() {
        #expect(runs(initial: NeverEqual(x: 1), writes: [NeverEqual(x: 1), NeverEqual(x: 1)]) == [1, 1])
    }

    @Test func anEquatableValueWithOtherBytesChangesEvenIfItsEqualityIsTrue() {
        #expect(runs(initial: AlwaysEqual(x: 2), writes: [AlwaysEqual(x: 3), AlwaysEqual(x: 3)]) == [2, 2])
    }

    @Test func anOrdinaryIntegerStillChangesOnlyWhenTheValueChanges() {
        #expect(runs(initial: 5, writes: [5, 6, 6]) == [1, 2, 2])
    }
}
