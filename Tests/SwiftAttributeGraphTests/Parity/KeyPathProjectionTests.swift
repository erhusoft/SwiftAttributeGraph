import Foundation
import Testing
@testable import SwiftAttributeGraph

/// What `Attribute[keyPath:]` and dynamic member lookup make (COVERAGE #22).
///
/// Natively a key path to a stored property makes an offset attribute (identifier `kind=1`): `\.b`, `\.a` at offset 0, `\.inner.x`, a
/// chain of projections, dynamic member lookup and `\.self`. A key path to a computed property makes a `Focus` rule (`kind=0`). An offset
/// is not counted as a node and reports the state of its source.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes) in
/// `tools/GraphContinuationProbe/Results/OffsetParity-2026-12-03` (`out-base`, `out-sem`, `out-sem2`; cases `kinds`, `semCounters`,
/// `semInRuleApply`, `semRuleSource`, `semStates`, `semSelf`, `semMixed`).
@Suite struct KeyPathProjectionTests {
    struct Inner { var x: Int; var y: Int }
    struct Pair { var a: Int; var b: Int; var inner: Inner; var sum: Int { a + b } }
    final class Counter { var n = 0 }
    struct MakesPair: Rule { let counter: Counter; var value: Pair { counter.n += 1; return Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4)) } }
    struct PairOf: Rule {
        var source: Attribute<Int>; let counter: Counter
        var value: Pair { counter.n += 1; return Pair(a: source.value, b: 2, inner: Inner(x: 3, y: 4)) }
    }
    struct ReadsFieldApply: Rule {
        var source: Attribute<Pair>; let sub: Subgraph; let counter: Counter
        var value: Int { counter.n += 1; return sub.apply { source[keyPath: \.b] }.value }
    }

    // MARK: - Nodes

    /// `semCounters`: `kb=+0,+0 sum=+1,+0 uo=+0,+0`.
    @Test func aStoredPropertyAddsNoNodeAndAComputedOneAddsARule() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        let n0 = graph.counter(for: .nodes)
        let b = sub.apply { p[keyPath: \.b] }
        #expect(graph.counter(for: .nodes) == n0)
        #expect(b.value == 2)
        #expect(graph.counter(for: .nodes) == n0)
        let sum = sub.apply { p[keyPath: \.sum] }
        #expect(graph.counter(for: .nodes) == n0 + 1)
        #expect(sum.value == 3)
        #expect(graph.counter(for: .nodes) == n0 + 1)
    }

    /// `kinds`: every spelling of a stored property is an offset, so none adds a node.
    @Test func everySpellingOfAStoredPropertyAddsNoNode() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        let n0 = graph.counter(for: .nodes)
        let a = sub.apply { p[keyPath: \.a] }
        let x = sub.apply { p[keyPath: \.inner.x] }
        let y = sub.apply { p[keyPath: \.inner][keyPath: \.y] }
        let b = sub.apply { p.b }
        let whole = sub.apply { p[keyPath: \.self] }
        #expect((a.value, x.value, y.value, b.value, whole.value.b) == (1, 3, 4, 2, 2))
        #expect(graph.counter(for: .nodes) == n0)
    }

    /// `semSelf`: `kind=1,same=false,b=2`: `\.self` is a new offset of the whole value, not the attribute itself.
    @Test func selfKeyPathIsANewOffsetOfTheWholeValue() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        let whole = sub.apply { p[keyPath: \.self] }
        #expect(whole != p)
        #expect(whole.value.b == 2)
    }

    /// `semInRuleApply`: a rule that projects a field under `apply` on each of 3 runs; `r1=3 r2=4 r3=5 runs=3,nodes=+0`.
    @Test func projectingInsideARuleAddsNoNode() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        let counter = Counter()
        let r = sub.apply { Attribute(ReadsFieldApply(source: p, sub: sub, counter: counter)) }
        let n0 = graph.counter(for: .nodes)
        var read: [Int] = []
        for v in 1...3 {
            _ = p.setValue(Pair(a: 1, b: 2 + v, inner: Inner(x: 3, y: 4)))
            read.append(r.value)
        }
        #expect(read == [3, 4, 5])
        #expect(counter.n == 3)
        #expect(graph.counter(for: .nodes) == n0)
    }

    // MARK: - State

    /// `semRuleSource`: `state=83,src=83 b=2,runs=1,state=88,src=88`.
    @Test func aProjectionReportsTheStateOfItsSource() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let counter = Counter()
        let p = sub.apply { Attribute(MakesPair(counter: counter)) }
        let b = sub.apply { p[keyPath: \.b] }
        #expect(b.valueState.rawValue == 83)
        #expect(p.valueState.rawValue == 83)
        #expect(b.value == 2)
        #expect(counter.n == 1)
        #expect(b.valueState.rawValue == 88)
        #expect(p.valueState.rawValue == 88)
    }

    /// `semStates`: `read=88,88 dirty=89,89 again=88,88,runs=2`.
    @Test func aProjectionFollowsTheStateOfItsSourceAfterAWrite() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let counter = Counter()
        let s0 = sub.apply { Attribute(value: 1) }
        let p = sub.apply { Attribute(PairOf(source: s0, counter: counter)) }
        let b = sub.apply { p[keyPath: \.b] }
        _ = b.value
        #expect((b.valueState.rawValue, p.valueState.rawValue) == (88, 88))
        _ = s0.setValue(2)
        #expect((b.valueState.rawValue, p.valueState.rawValue) == (89, 89))
        _ = b.value
        #expect((b.valueState.rawValue, p.valueState.rawValue) == (88, 88))
        #expect(counter.n == 2)
    }

    // MARK: - Comparison

    struct AlwaysEqual: Equatable { var n: Int; static func == (l: AlwaysEqual, r: AlwaysEqual) -> Bool { true } }
    final class Box {}
    struct Mixed { var s: String; var e: AlwaysEqual; var k: AnyObject; var n: Int }
    struct Reader<T>: Rule { var source: Attribute<T>; let counter: Counter; var value: Int { counter.n += 1; _ = source.value; return counter.n } }
    @inline(never) static func text(_ count: Int) -> String { String(repeating: "s", count: count) }

    /// `semMixed`, which natively equals `semMixedUO`: n=2,1,1,2 e=2,1,1,2 s+n=2,1,1,3 s=3,1,1,3 k=3,1,2,3. Each reader edge compares
    /// its field with the layout (#23): the first write of the type misses it and compares bytes.
    @Test func aProjectionComparesItsFieldAsAnOffsetDoes() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let box = Box()
        let m = sub.apply { Attribute(value: Mixed(s: Self.text(40), e: AlwaysEqual(n: 1), k: box, n: 1)) }
        let counters = (0..<4).map { _ in Counter() }
        let readers = [
            sub.apply { Attribute(Reader(source: m[keyPath: \.s], counter: counters[0])) },
            sub.apply { Attribute(Reader(source: m[keyPath: \.e], counter: counters[1])) },
            sub.apply { Attribute(Reader(source: m[keyPath: \.k], counter: counters[2])) },
            sub.apply { Attribute(Reader(source: m[keyPath: \.n], counter: counters[3])) },
        ]
        func runs() -> [Int] { readers.forEach { _ = $0.value }; return counters.map(\.n) }
        #expect(runs() == [1, 1, 1, 1])
        _ = m.setValue(Mixed(s: Self.text(40), e: AlwaysEqual(n: 1), k: box, n: 2))
        #expect(runs() == [2, 1, 1, 2])
        _ = m.setValue(Mixed(s: Self.text(40), e: AlwaysEqual(n: 2), k: box, n: 2))
        #expect(runs() == [2, 1, 1, 2])
        _ = m.setValue(Mixed(s: Self.text(40), e: AlwaysEqual(n: 2), k: box, n: 3))
        #expect(runs() == [2, 1, 1, 3])
        _ = m.setValue(Mixed(s: Self.text(41), e: AlwaysEqual(n: 2), k: box, n: 3))
        #expect(runs() == [3, 1, 1, 3])
        _ = m.setValue(Mixed(s: Self.text(41), e: AlwaysEqual(n: 2), k: Box(), n: 3))
        #expect(runs() == [3, 1, 2, 3])
    }

    // MARK: - Creation needs a current subgraph

    /// Native `create_offset_attribute` (15.8.3 C `0x1b1a6d07c`) reads the current subgraph of the thread after the zero-offset shortcut and
    /// stops when there is none (`.cold.1`). Measured in `OffsetParity-2026-12-03`: `kpNoSubgraph` and `uoNoSubgraph` stop before `made`.
    static func pairOutsideAnySubgraph() -> Attribute<Pair> {
        let graph = Graph()
        Unmanaged.passRetained(graph)
        return Subgraph(graph: graph).apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
    }

    @Test func aKeyPathProjectionWithNoCurrentSubgraphStops() async {
        await #expect(processExitsWith: .failure) {
            let p = KeyPathProjectionTests.pairOutsideAnySubgraph()
            _ = p[keyPath: \.b]
        }
    }

    @Test func anOffsetWithNoCurrentSubgraphStops() async {
        await #expect(processExitsWith: .failure) {
            let p = KeyPathProjectionTests.pairOutsideAnySubgraph()
            _ = p.unsafeOffset(at: 8, as: Int.self)
        }
    }

    /// `semInRule`: a rule body has no current subgraph of its own (`semCurrentInRule`: `current=0` when read from outside any subgraph),
    /// so projecting there stops on the first read.
    struct ReadsField: Rule { var source: Attribute<Pair>; var value: Int { source[keyPath: \.b].value } }
    @Test func projectingInARuleReadFromOutsideAnySubgraphStops() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            Unmanaged.passRetained(graph)
            let sub = Subgraph(graph: graph)
            let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
            let r = sub.apply { Attribute(ReadsField(source: p)) }
            _ = r.value
        }
    }

    /// Read in C, not measured: the zero-offset shortcut comes first, so an offset 0 of the same size of an offset is the offset itself, with no
    /// current subgraph.
    @Test func aZeroOffsetOfAnOffsetOfTheSameSizeNeedsNoSubgraph() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        let p = sub.apply { Attribute(value: Pair(a: 1, b: 2, inner: Inner(x: 3, y: 4))) }
        let b = sub.apply { p.unsafeOffset(at: 8, as: Int.self) }
        #expect(Subgraph.current == nil)
        #expect(b.unsafeOffset(at: 0, as: Int.self) == b)
    }

    struct Labeled { var name: String; var count: Int }
    /// Engine only: a source made with a policy of the engine's own (`.viewValue`, the default of `makeInput` and `makeRule`) has no
    /// native mode. The edge of a projection of it compares the field with that same policy, as the `Focus` rule did, rather than its
    /// bytes: a `String` with the same content in new storage does not rerun the reader.
    @Test func aProjectionOfASourceWithAnEnginePolicyComparesTheFieldWithThatPolicy() {
        let graph = Graph()
        let source = graph.makeInput(Labeled(name: Self.text(40), count: 1))
        let counter = Counter()
        let name = graph.withCurrent(graph.rootSubgraph) { source[keyPath: \.name] }
        let reader = graph.makeRule(Reader(source: name, counter: counter))
        #expect(graph.value(of: reader) == 1)
        graph.setValue(Labeled(name: Self.text(40), count: 2), for: source)
        #expect(graph.value(of: reader) == 1)
        graph.setValue(Labeled(name: Self.text(41), count: 2), for: source)
        #expect(graph.value(of: reader) == 2)
    }
}
