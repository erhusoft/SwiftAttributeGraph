import Foundation
import Testing
@testable import SwiftAttributeGraph

/// How the edge of a reader of an offset attribute decides that the range it reads changed (COVERAGE #23).
///
/// Native `AG::Graph::mark_changed` (15.7.9 C `0x18a8845f8`) calls `compare_edge_values` (`0x18a8857a4`) for each reader edge that goes
/// through an indirect identifier. It compares the range `[offset, offset + size)` of the old and new value with
/// `LayoutDescriptor::compare_partial` (`0x18a880e58`), using the layout of the source's type in the mode of its attribute type (`flags & 3`,
/// options `| 0x100`, fetched in the background):
/// - the fields inside the range are compared with the layout: `==` for an `Equatable` field (a POD needs mode 3), the tag and payload of
///   an enum, and identity for a reference;
/// - a field the range cuts is compared by its bytes, the part inside the range (`find_partial` `0x18a88665c` at the start; at the end,
///   the `==` item of `Compare::operator()` `0x18a879c70`);
/// - with no layout yet (the first request of the type and mode in the process), the bytes. The write that misses compares its edges by
///   bytes too: the layout is not published yet.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes, 100 ms between steps) in
/// `tools/GraphContinuationProbe/Results/OffsetCompare-2026-12-03` (`out-base/*.native.txt`). Each test uses types of its own: the layout
/// cache is the process's.
@Suite struct OffsetEdgeComparisonTests {
    struct AlwaysEqual: Equatable { var n: Int; static func == (l: AlwaysEqual, r: AlwaysEqual) -> Bool { true } }
    final class Box {}
    final class Counter { var n = 0 }
    struct Reader<T>: Rule { var source: Attribute<T>; let counter: Counter; var value: Int { counter.n += 1; _ = source.value; return counter.n } }

    /// A value of four fields; `Tag` makes a type of its own for each test.
    struct Mixed<Tag> { var s: String; var e: AlwaysEqual; var k: AnyObject; var n: Int }
    struct Named<Tag> { var name: String; var id: Int }
    struct Outer<Tag> { var tag: Int; var inner: Named<Tag> }
    enum Choice<Tag> { case a(String), b(Int) }
    struct WithEnum<Tag> { var tag: Int; var c: Choice<Tag> }
    struct StringAndByte { var s: String; var b: UInt8 }

    @inline(never) static func text(_ count: Int) -> String { String(repeating: "s", count: count) }  // a new heap string on every call

    /// A graph with readers of offsets of one source; `runs` gives the runs of each reader after reading them all.
    final class Fixture {
        let graph = Graph()
        let sub: Subgraph
        private var readers: [(Attribute<Int>, Counter)] = []

        init() { sub = Subgraph(graph: graph) }
        func make<R>(_ body: () -> R) -> R { sub.apply(body) }

        func watch<T>(_ attribute: Attribute<T>) {
            let counter = Counter()
            readers.append((make { Attribute(Reader(source: attribute, counter: counter)) }, counter))
        }

        func offset<S, T>(_ source: Attribute<S>, _ at: Int, _ type: T.Type) -> Attribute<T> {
            make { source.unsafeOffset(at: at, as: type) }
        }

        var runs: [Int] { readers.map { _ = $0.0.value; return $0.1.n } }

        /// Writes `value` to a new input of the same type, so the layout of `S` in mode 3 is fetched (the cold miss) before the test.
        func warm<S>(_ first: S, _ second: S) {
            let input = make { Attribute(value: first) }
            _ = input.setValue(second)
        }
    }

    static func offsets<Tag>(_ f: Fixture, _ m: Attribute<Mixed<Tag>>) {
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.s)!, String.self))
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.e)!, AlwaysEqual.self))
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.k)!, AnyObject.self))
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.n)!, Int.self))
    }

    // MARK: - Fields of a Mixed input

    private enum Warm {}
    /// `mixedWarm`: n=T:1,1,1,2 e=F:1,1,1,2 s+n=T:1,1,1,3 s=T:2,1,1,3 k=T:2,1,2,3.
    @Test func eachFieldIsComparedWithItsLayoutOnceTheLayoutIsReady() {
        let f = Fixture(), box = Box()
        f.warm(Mixed<Warm>(s: Self.text(40), e: .init(n: 1), k: box, n: 1), Mixed<Warm>(s: Self.text(40), e: .init(n: 1), k: box, n: 9))
        let m = f.make { Attribute(value: Mixed<Warm>(s: Self.text(40), e: .init(n: 1), k: box, n: 1)) }
        Self.offsets(f, m)
        #expect(f.runs == [1, 1, 1, 1])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 1), k: box, n: 2)))
        #expect(f.runs == [1, 1, 1, 2])
        #expect(!m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 2)))
        #expect(f.runs == [1, 1, 1, 2])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [1, 1, 1, 3])
        #expect(m.setValue(Mixed(s: Self.text(41), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [2, 1, 1, 3])
        #expect(m.setValue(Mixed(s: Self.text(41), e: .init(n: 2), k: Box(), n: 3)))
        #expect(f.runs == [2, 1, 2, 3])
    }

    private enum Cold {}
    /// `mixedCold`: the first write of the type is the miss, and its edges compare bytes; n=T:2,1,1,2 e=F:2,1,1,2 s+n=T:2,1,1,3 s=T:3,1,1,3
    /// k=T:3,1,2,3.
    @Test func theWriteThatMissesTheLayoutComparesItsEdgesByBytes() {
        let f = Fixture(), box = Box()
        let m = f.make { Attribute(value: Mixed<Cold>(s: Self.text(40), e: .init(n: 1), k: box, n: 1)) }
        Self.offsets(f, m)
        #expect(f.runs == [1, 1, 1, 1])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 1), k: box, n: 2)))
        #expect(f.runs == [2, 1, 1, 2])
        #expect(!m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 2)))
        #expect(f.runs == [2, 1, 1, 2])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [2, 1, 1, 3])
        #expect(m.setValue(Mixed(s: Self.text(41), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [3, 1, 1, 3])
        #expect(m.setValue(Mixed(s: Self.text(41), e: .init(n: 2), k: Box(), n: 3)))
        #expect(f.runs == [3, 1, 2, 3])
    }

    // MARK: - A range that cuts a field

    private enum StraddleEnd {}
    /// `straddleEnd`: the whole `s` and the first byte of `e`; sameS,e+n=T:2 newS,n=T:2 newS,e+n=T:3.
    @Test func aFieldCutAtTheEndOfTheRangeIsComparedByItsBytes() {
        let f = Fixture(), box = Box(), s0 = Self.text(40)
        f.warm(Mixed<StraddleEnd>(s: s0, e: .init(n: 1), k: box, n: 1), Mixed<StraddleEnd>(s: s0, e: .init(n: 1), k: box, n: 9))
        let m = f.make { Attribute(value: Mixed<StraddleEnd>(s: s0, e: .init(n: 1), k: box, n: 1)) }
        f.watch(f.offset(m, MemoryLayout<Mixed<StraddleEnd>>.offset(of: \.s)!, StringAndByte.self))
        #expect(f.runs == [1])
        #expect(m.setValue(Mixed(s: s0, e: .init(n: 2), k: box, n: 2)))
        #expect(f.runs == [2])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [2])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 3), k: box, n: 4)))
        #expect(f.runs == [3])
    }

    private enum StraddleStart {}
    /// `straddleStart`: the last 8 bytes of `s` and the whole `e`; sameS,e+n=T:1 newS,n=T:2.
    @Test func aFieldCutAtTheStartOfTheRangeIsComparedByItsBytes() {
        let f = Fixture(), box = Box(), s0 = Self.text(40)
        f.warm(Mixed<StraddleStart>(s: s0, e: .init(n: 1), k: box, n: 1), Mixed<StraddleStart>(s: s0, e: .init(n: 1), k: box, n: 9))
        let m = f.make { Attribute(value: Mixed<StraddleStart>(s: s0, e: .init(n: 1), k: box, n: 1)) }
        f.watch(f.offset(m, MemoryLayout<Mixed<StraddleStart>>.offset(of: \.s)! + 8, (Int, AlwaysEqual).self))
        #expect(f.runs == [1])
        #expect(m.setValue(Mixed(s: s0, e: .init(n: 2), k: box, n: 2)))
        #expect(f.runs == [1])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 2), k: box, n: 3)))
        #expect(f.runs == [2])
    }

    // MARK: - Nested values

    private enum Nested {}
    /// `nested`: `inner`, its `name` and its `id`; newName,tag=T:1,1,1 name=T:2,2,1 id=T:3,2,2.
    @Test func aStructFieldIsComparedWithTheLayoutOfItsFields() {
        let f = Fixture()
        f.warm(Outer<Nested>(tag: 0, inner: .init(name: Self.text(40), id: 1)), Outer<Nested>(tag: 9, inner: .init(name: Self.text(40), id: 1)))
        let m = f.make { Attribute(value: Outer<Nested>(tag: 0, inner: .init(name: Self.text(40), id: 1))) }
        let inner = MemoryLayout<Outer<Nested>>.offset(of: \.inner)!
        f.watch(f.offset(m, inner, Named<Nested>.self))
        f.watch(f.offset(m, inner + MemoryLayout<Named<Nested>>.offset(of: \.name)!, String.self))
        f.watch(f.offset(m, inner + MemoryLayout<Named<Nested>>.offset(of: \.id)!, Int.self))
        #expect(f.runs == [1, 1, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(40), id: 1))))
        #expect(f.runs == [1, 1, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(41), id: 1))))
        #expect(f.runs == [2, 2, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(41), id: 2))))
        #expect(f.runs == [3, 2, 2])
    }

    private enum Chain {}
    /// `chain`: offsets of the offset `inner`; newName,tag=T:1,1 name=T:2,1 id=T:2,2.
    @Test func anOffsetOfAnOffsetComparesItsRangeOfTheSource() {
        let f = Fixture()
        f.warm(Outer<Chain>(tag: 0, inner: .init(name: Self.text(40), id: 1)), Outer<Chain>(tag: 9, inner: .init(name: Self.text(40), id: 1)))
        let m = f.make { Attribute(value: Outer<Chain>(tag: 0, inner: .init(name: Self.text(40), id: 1))) }
        let inner = f.offset(m, MemoryLayout<Outer<Chain>>.offset(of: \.inner)!, Named<Chain>.self)
        f.watch(f.offset(inner, MemoryLayout<Named<Chain>>.offset(of: \.name)!, String.self))
        f.watch(f.offset(inner, MemoryLayout<Named<Chain>>.offset(of: \.id)!, Int.self))
        #expect(f.runs == [1, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(40), id: 1))))
        #expect(f.runs == [1, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(41), id: 1))))
        #expect(f.runs == [2, 1])
        #expect(m.setValue(Outer(tag: 1, inner: .init(name: Self.text(41), id: 2))))
        #expect(f.runs == [2, 2])
    }

    private enum EnumField {}
    /// `enumField`: newA,tag=T:1 a=T:2 b=T:3.
    @Test func anEnumFieldIsComparedByItsTagAndPayload() {
        let f = Fixture()
        f.warm(WithEnum<EnumField>(tag: 0, c: .a(Self.text(40))), WithEnum<EnumField>(tag: 9, c: .a(Self.text(40))))
        let m = f.make { Attribute(value: WithEnum<EnumField>(tag: 0, c: .a(Self.text(40)))) }
        f.watch(f.offset(m, MemoryLayout<WithEnum<EnumField>>.offset(of: \.c)!, Choice<EnumField>.self))
        #expect(f.runs == [1])
        #expect(m.setValue(WithEnum(tag: 1, c: .a(Self.text(40)))))
        #expect(f.runs == [1])
        #expect(m.setValue(WithEnum(tag: 1, c: .a(Self.text(41)))))
        #expect(f.runs == [2])
        #expect(m.setValue(WithEnum(tag: 1, c: .b(1))))
        #expect(f.runs == [3])
    }

    private enum Whole {}
    /// `wholeRange`: an offset at 0 of the whole size counts as changed whenever the value changed; newS,n=T:2.
    @Test func anOffsetOfTheWholeValueCountsAsChanged() {
        let f = Fixture(), box = Box()
        f.warm(Mixed<Whole>(s: Self.text(40), e: .init(n: 1), k: box, n: 1), Mixed<Whole>(s: Self.text(40), e: .init(n: 1), k: box, n: 9))
        let m = f.make { Attribute(value: Mixed<Whole>(s: Self.text(40), e: .init(n: 1), k: box, n: 1)) }
        f.watch(f.offset(m, 0, Mixed<Whole>.self))
        #expect(f.runs == [1])
        #expect(m.setValue(Mixed(s: Self.text(40), e: .init(n: 1), k: box, n: 2)))
        #expect(f.runs == [2])
    }

    // MARK: - A rule as the source

    struct MakesMixed<Tag>: Rule {
        var trigger: Attribute<Int>; let box: Box
        var value: Mixed<Tag> { Mixed(s: OffsetEdgeComparisonTests.text(40), e: .init(n: 1), k: box, n: trigger.value) }
    }
    struct MakesMixedBitwise<Tag>: Rule {
        static var comparisonMode: ComparisonMode { .bitwise }
        var trigger: Attribute<Int>; let box: Box
        var value: Mixed<Tag> { Mixed(s: OffsetEdgeComparisonTests.text(40), e: .init(n: 1), k: box, n: trigger.value) }
    }
    struct MakesMixedIndirect<Tag>: Rule {
        static var comparisonMode: ComparisonMode { .indirect }
        var trigger: Attribute<Int>; let box: Box
        var value: Mixed<Tag> { Mixed(s: OffsetEdgeComparisonTests.text(40), e: .init(n: 1), k: box, n: trigger.value) }
    }

    /// The runs of the readers of `s` and `n` of `make`'s rule after each of three writes to its trigger.
    static func ruleSteps<Tag>(_ make: (Attribute<Int>, Box) -> Attribute<Mixed<Tag>>) -> [[Int]] {
        let f = Fixture(), box = Box()
        let trigger = f.make { Attribute(value: 1) }
        let m = f.make { make(trigger, box) }
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.s)!, String.self))
        f.watch(f.offset(m, MemoryLayout<Mixed<Tag>>.offset(of: \.n)!, Int.self))
        _ = f.runs
        return (2...4).map { _ = trigger.setValue($0); return f.runs }
    }

    private enum RuleMode2 {}
    /// `ruleSource`: mode 2, the default; the first comparison of the output misses (bytes), later ones use `==`; n2:2,2 n3:2,3 n4:2,4.
    @Test func aRuleSourceComparesTheRangeInItsModeTwo() {
        #expect(Self.ruleSteps { t, b in Attribute(MakesMixed<RuleMode2>(trigger: t, box: b)) } == [[2, 2], [2, 3], [2, 4]])
    }

    private enum RuleMode0 {}
    /// `ruleSourceBitwise`: mode 0 compares a `String` by its bytes; n2:2,2 n3:3,3 n4:4,4.
    @Test func aRuleSourceInModeZeroComparesTheRangeByBytes() {
        #expect(Self.ruleSteps { t, b in Attribute(MakesMixedBitwise<RuleMode0>(trigger: t, box: b)) } == [[2, 2], [3, 3], [4, 4]])
    }

    private enum RuleMode1 {}
    /// `ruleSourceIndirect`: mode 1 does not use `==` either; n2:2,2 n3:3,3 n4:4,4.
    @Test func aRuleSourceInModeOneComparesTheRangeByBytes() {
        #expect(Self.ruleSteps { t, b in Attribute(MakesMixedIndirect<RuleMode1>(trigger: t, box: b)) } == [[2, 2], [3, 3], [4, 4]])
    }
}
