import Foundation
import Testing
@testable import SwiftAttributeGraph

/// How native compares a value by the shape of its type, when the type itself is not compared with `==` (`LayoutDescriptor` builder,
/// heap mode 0: `make_layout`, `visit_element`, `visit_case`, `visit_existential`; `compare_indirect`, `compare_existential_values`).
/// A type of size 0 has no layout. A type is compared with its `==` when it is `Equatable` and the mode reaches its threshold (3 for a
/// POD, 2 otherwise). Otherwise:
/// - a struct or a tuple compares each field as its type would be compared at the top, and a field with no layout by its bytes; a
///   `weak` or `unowned` field by its bytes; building the layout builds each field's at once, which warms the field's entry;
/// - an enum compares the tag, then the payload as a field; an `indirect` payload is the box pointer in mode 0, and otherwise the same
///   box is equal and another is compared with the payload's layout, asked for without waiting;
/// - an existential is its bytes in mode 0, and in mode 1 when it is class-bound; otherwise the dynamic types must be equal, the same
///   projected value is equal, and another is compared with the dynamic type's layout, asked for without waiting (bytes while cold);
/// - a class has no layout (its bytes, identity, as a field); a function, a metatype and anything else is its bytes.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release equal, 3 of 3 fresh processes, 100 ms between the steps of a sequence) in
/// `tools/GraphContinuationProbe/Results/FieldLayout-2026-12-03` (`out2/`: `*.native.txt` warm with options `0x300 | mode`,
/// `*.native.cold.txt` and `*.native.cold2.txt` the sequences). The engine publishes a layout right after the miss, so its second
/// request stands for native's after the background queue ran. Each test whose result depends on the cache uses types of its own.
@Suite struct FieldLayoutComparisonTests {
    @inline(never) static func fresh() -> [Int] { (1...2).map { $0 } }        // a new buffer on every call
    @inline(never) static func string40() -> String { String(repeating: "s", count: 40) }

    /// `eq` or `ne` per mode 0…3, each compared warm (`0x300 | mode`: the layout and every layout it asks for are built at once).
    static func modes<T>(_ left: () -> T, _ right: () -> T) -> String {
        (0...3).map { m in
            compareValues(left(), right(), options: ComparisonOptions(rawValue: 0x300 | UInt32(m))) ? "eq" : "ne"
        }.joined(separator: " ")
    }

    static func cv<T>(_ left: T, _ right: T, _ options: UInt32) -> String {
        compareValues(left, right, options: ComparisonOptions(rawValue: options)) ? "eq" : "ne"
    }

    // MARK: - Warm, by shape (`out2/*.native.txt`)

    final class Plain {}
    final class EqualClass: Equatable { static func == (l: EqualClass, r: EqualClass) -> Bool { true } }
    nonisolated(unsafe) static let kept = Plain()
    nonisolated(unsafe) static let keptEqual = EqualClass()

    struct ArrayField { var a: [Int] }
    struct ArrayAndDouble { var a: [Int]; var d: Double }
    struct IntAndString { var x: Int; var s: String }
    struct DoubleField { var d: Double }
    struct NestedStruct { var inner: ArrayField; var n: Int }
    struct TupleField { var t: ([Int], Int) }

    @Test func aStructComparesEachFieldAsItsType() {
        #expect(Self.modes({ ArrayField(a: Self.fresh()) }, { ArrayField(a: Self.fresh()) }) == "ne ne eq eq")            // S1
        #expect(Self.modes({ IntAndString(x: 1, s: Self.string40()) }, { IntAndString(x: 1, s: Self.string40()) }) == "ne ne eq eq")  // S3
        #expect(Self.modes({ NestedStruct(inner: ArrayField(a: Self.fresh()), n: 1) },
                           { NestedStruct(inner: ArrayField(a: Self.fresh()), n: 1) }) == "ne ne eq eq")                   // S7
        #expect(Self.modes({ TupleField(t: (Self.fresh(), 1)) }, { TupleField(t: (Self.fresh(), 1)) }) == "ne ne eq eq")    // S21
    }

    @Test func aTupleComparesEachElementAsItsType() {  // T
        #expect(Self.modes({ (Self.fresh(), 1) }, { (Self.fresh(), 1) }) == "ne ne eq eq")
    }

    /// A POD field reaches `==` only in mode 3: `0.0` and `-0.0` differ in their bytes.
    @Test func aPODFieldIsComparedWithEqualsOnlyInModeThree() {
        #expect(Self.modes({ DoubleField(d: 0.0) }, { DoubleField(d: -0.0) }) == "ne ne ne eq")                                     // S20
        #expect(Self.modes({ ArrayAndDouble(a: Self.fresh(), d: 0.0) }, { ArrayAndDouble(a: Self.fresh(), d: -0.0) }) == "ne ne ne eq")  // S2
    }

    struct PlainField { var r: Plain }
    struct EqualClassField { var r: EqualClass }
    struct OptionalEqualClassField { var c: EqualClass? }
    struct WeakField { weak var r: Plain? }
    struct WeakEqualClassField { weak var c: EqualClass? }
    struct UnownedField { unowned var u: Plain }

    @Test func aClassFieldIsItsIdentityUnlessItIsEquatable() {
        #expect(Self.modes({ PlainField(r: Plain()) }, { PlainField(r: Plain()) }) == "ne ne ne ne")                     // S4 other
        #expect(Self.modes({ PlainField(r: Self.kept) }, { PlainField(r: Self.kept) }) == "eq eq eq eq")                 // S4 same
        #expect(Self.modes({ EqualClassField(r: EqualClass()) }, { EqualClassField(r: EqualClass()) }) == "ne ne eq eq") // S5
        #expect(Self.modes({ OptionalEqualClassField(c: EqualClass()) }, { OptionalEqualClassField(c: EqualClass()) }) == "ne ne eq eq")  // S26
    }

    @Test func aWeakOrUnownedFieldIsItsBytes() {
        #expect(Self.modes({ WeakField(r: Self.kept) }, { WeakField(r: Self.kept) }) == "eq eq eq eq")                   // S6
        #expect(Self.modes({ WeakEqualClassField(c: Self.keptEqual) }, { WeakEqualClassField(c: EqualClass()) }) == "ne ne ne ne")  // S28
        #expect(Self.modes({ UnownedField(u: Self.kept) }, { UnownedField(u: Self.kept) }) == "eq eq eq eq")             // S24
    }

    struct ArrayOfNonEquatable { var a: [ArrayField] }
    @Test func aNonEquatableArrayIsItsBuffer() {
        #expect(Self.modes({ ArrayOfNonEquatable(a: [ArrayField(a: Self.fresh())]) },
                           { ArrayOfNonEquatable(a: [ArrayField(a: Self.fresh())]) }) == "ne ne ne ne")                  // S27
        #expect(Self.modes({ Optional([ArrayField(a: Self.fresh())]) }, { Optional([ArrayField(a: Self.fresh())]) }) == "ne ne ne ne")  // O
    }

    enum ArrayPayload { case a([Int]); case b }
    enum DoublePayload { case a(Double); case b }
    enum StructPayload { case a(ArrayField); case b(Int) }
    struct EnumField { var e: ArrayPayload }
    struct OptionalStructField { var o: ArrayField? }

    @Test func anEnumComparesTheTagThenThePayloadAsAField() {
        #expect(Self.modes({ ArrayPayload.a(Self.fresh()) }, { ArrayPayload.a(Self.fresh()) }) == "ne ne eq eq")         // E9 a
        #expect(Self.modes({ ArrayPayload.b }, { ArrayPayload.b }) == "eq eq eq eq")                                     // E9 b
        #expect(Self.modes({ DoublePayload.a(0.0) }, { DoublePayload.a(-0.0) }) == "ne ne ne eq")                        // E10
        #expect(Self.modes({ StructPayload.a(ArrayField(a: Self.fresh())) }, { StructPayload.a(ArrayField(a: Self.fresh())) }) == "ne ne eq eq")  // E23
        #expect(Self.modes({ EnumField(e: .a(Self.fresh())) }, { EnumField(e: .a(Self.fresh())) }) == "ne ne eq eq")     // S22
        #expect(Self.modes({ OptionalStructField(o: ArrayField(a: Self.fresh())) },
                           { OptionalStructField(o: ArrayField(a: Self.fresh())) }) == "ne ne eq eq")                    // S13
    }

    indirect enum IndirectArray { case a([Int]); case b }
    indirect enum IndirectInt { case a(Int); case b }

    /// Mode 0 compares the box pointers; from mode 1 the payloads.
    @Test func anIndirectPayloadIsComparedFromModeOne() {
        #expect(Self.modes({ IndirectArray.a(Self.fresh()) }, { IndirectArray.a(Self.fresh()) }) == "ne ne eq eq")       // E11
        #expect(Self.modes({ IndirectInt.a(1) }, { IndirectInt.a(1) }) == "ne eq eq eq")                                 // E31
    }

    protocol Marker {}
    struct MarkedArray: Marker, Equatable { var a: [Int] }
    struct Big { var a, b, c, d, e: Int }                 // too large for the inline buffer of an existential: it is boxed
    struct AnyField { var any: Any }
    struct MarkerField { var p: any Marker }
    struct ObjectField { var c: AnyObject }

    /// From mode 1 (mode 2 for a class-bound existential) the values are compared as their dynamic type.
    @Test func anExistentialIsComparedAsItsDynamicType() {
        #expect(Self.modes({ AnyField(any: Self.fresh()) }, { AnyField(any: Self.fresh()) }) == "ne ne eq eq")           // S14 [Int]
        #expect(Self.modes({ AnyField(any: ArrayField(a: Self.fresh())) }, { AnyField(any: ArrayField(a: Self.fresh())) }) == "ne ne eq eq")  // S14 S1
        #expect(Self.modes({ MarkerField(p: MarkedArray(a: Self.fresh())) }, { MarkerField(p: MarkedArray(a: Self.fresh())) }) == "ne ne eq eq")  // S15
        #expect(Self.modes({ ObjectField(c: EqualClass()) }, { ObjectField(c: EqualClass()) }) == "ne ne eq eq")         // S25
        #expect(Self.modes({ AnyField(any: Big(a: 1, b: 2, c: 3, d: 4, e: 5)) },
                           { AnyField(any: Big(a: 1, b: 2, c: 3, d: 4, e: 5)) }) == "ne eq eq eq")                       // S30
        #expect(Self.modes({ Self.fresh() as Any }, { Self.fresh() as Any }) == "ne ne eq eq")                           // A
    }

    struct ClosureField { var f: () -> Int }
    struct MetatypeField { var t: Any.Type }
    @inline(never) static func capture() -> () -> Int { let a = fresh(); return { a.count } }
    @inline(never) static func captureInt(_ n: Int) -> () -> Int { var x = n; x += 1; return { x } }

    @Test func aFunctionAndAMetatypeAreTheirBytes() {
        #expect(Self.modes({ ClosureField(f: Self.capture()) }, { ClosureField(f: Self.capture()) }) == "ne ne ne ne")   // S16
        #expect(Self.modes({ Self.capture() }, { Self.capture() }) == "ne ne ne ne")                                     // F
        #expect(Self.modes({ Self.captureInt(1) }, { Self.captureInt(1) }) == "ne ne ne ne")                             // F Int
        #expect(Self.modes({ MetatypeField(t: Int.self) }, { MetatypeField(t: Int.self) }) == "eq eq eq eq")             // S17
    }

    // MARK: - Cold, in order (`out2/*.native.cold.txt`, `out2/*.native.cold2.txt`)

    /// Building a layout builds its fields' layouts at once: the field's entry is warm afterwards (`c-S1`: ne eq eq; `c-S1m2`).
    struct WarmedField: Equatable { var a: [Int] }
    struct WarmingOuter { var f: WarmedField }
    @Test func buildingALayoutWarmsTheEntryOfEachField() {
        let outer = { WarmingOuter(f: WarmedField(a: Self.fresh())) }
        #expect(Self.cv(outer(), outer(), 0x103) == "ne")
        #expect(Self.cv(outer(), outer(), 0x103) == "eq")
        #expect(Self.cv(WarmedField(a: Self.fresh()), WarmedField(a: Self.fresh()), 0x103) == "eq")
    }

    struct WarmedFieldTwo: Equatable { var a: [Int] }
    struct WarmingOuterTwo { var f: WarmedFieldTwo }
    @Test func buildingALayoutInModeTwoWarmsTheFieldInModeTwo() {
        let outer = { WarmingOuterTwo(f: WarmedFieldTwo(a: Self.fresh())) }
        #expect(Self.cv(outer(), outer(), 0x102) == "ne")
        #expect(Self.cv(outer(), outer(), 0x102) == "eq")
        #expect(Self.cv(WarmedFieldTwo(a: Self.fresh()), WarmedFieldTwo(a: Self.fresh()), 0x102) == "eq")
        #expect(Self.cv(WarmedFieldTwo(a: Self.fresh()), WarmedFieldTwo(a: Self.fresh()), 0x103) == "ne")   // mode 3 is another entry
    }

    /// The dynamic type of an existential has a cold window of its own (`c-S14`: ne ne eq).
    struct DynamicValue: Equatable { var a: [Int] }
    struct ExistentialOuter { var any: Any }
    @Test func theDynamicTypeOfAnExistentialFieldIsColdOnce() {
        let outer = { ExistentialOuter(any: DynamicValue(a: Self.fresh())) }
        #expect(Self.cv(outer(), outer(), 0x103) == "ne")
        #expect(Self.cv(outer(), outer(), 0x103) == "ne")
        #expect(Self.cv(outer(), outer(), 0x103) == "eq")
    }

    /// With the dynamic type warm, only the outer type is cold (`c-S14w`: ne eq ne eq).
    struct WarmDynamicValue: Equatable { var a: [Int] }
    struct WarmExistentialOuter { var any: Any }
    @Test func aWarmDynamicTypeLeavesOnlyTheOuterTypeCold() {
        #expect(Self.cv(WarmDynamicValue(a: Self.fresh()), WarmDynamicValue(a: Self.fresh()), 0x103) == "ne")
        #expect(Self.cv(WarmDynamicValue(a: Self.fresh()), WarmDynamicValue(a: Self.fresh()), 0x103) == "eq")
        let outer = { WarmExistentialOuter(any: WarmDynamicValue(a: Self.fresh())) }
        #expect(Self.cv(outer(), outer(), 0x103) == "ne")
        #expect(Self.cv(outer(), outer(), 0x103) == "eq")
    }

    /// An existential at the top: its own entry, then the dynamic type's (`c-A`: ne ne eq; `c-Aw`: ne eq ne). A protocol of its own,
    /// because `Any` is the entry of every test that compares an `Any`.
    protocol ColdTop {}
    struct ColdTopValue: ColdTop, Equatable { var a: [Int] }
    @Test func anExistentialAtTheTopIsColdThenItsDynamicTypeIs() {
        let value = { ColdTopValue(a: Self.fresh()) as any ColdTop }
        #expect(Self.cv(value(), value(), 0x103) == "ne")
        #expect(Self.cv(value(), value(), 0x103) == "ne")
        #expect(Self.cv(value(), value(), 0x103) == "eq")
    }

    protocol WarmTop {}
    struct WarmTopValue: WarmTop, Equatable { var a: [Int] }
    @Test func anExistentialAtTheTopWithAWarmDynamicTypeIsColdOnce() {
        #expect(Self.cv(WarmTopValue(a: Self.fresh()), WarmTopValue(a: Self.fresh()), 0x103) == "ne")
        #expect(Self.cv(WarmTopValue(a: Self.fresh()), WarmTopValue(a: Self.fresh()), 0x103) == "eq")
        let value = { WarmTopValue(a: Self.fresh()) as any WarmTop }
        #expect(Self.cv(value(), value(), 0x103) == "ne")
        #expect(Self.cv(value(), value(), 0x103) == "eq")
    }

    /// An indirect payload has a cold window of its own: building the enum's layout does not warm it (`c-E11`: ne ne eq).
    struct IndirectPayloadValue: Equatable { var a: [Int] }
    indirect enum ColdIndirect { case a(IndirectPayloadValue); case b }
    @Test func anIndirectPayloadIsColdOnce() {
        let value = { ColdIndirect.a(IndirectPayloadValue(a: Self.fresh())) }
        #expect(Self.cv(value(), value(), 0x103) == "ne")
        #expect(Self.cv(value(), value(), 0x103) == "ne")
        #expect(Self.cv(value(), value(), 0x103) == "eq")
    }

    /// Mode 1 has a cold window too; cold, an existential's and an indirect payload's values are compared by their bytes, so a boxed POD
    /// is equal at once (`c-S30m1`, `c-Bigm1`, `c-E31m1`: ne eq eq).
    struct BigOne { var a, b, c, d, e: Int }
    struct BigOneOuter { var any: Any }
    indirect enum IndirectOne { case a(Int); case b }
    protocol OneTop {}
    struct BigOneTop: OneTop { var a, b, c, d, e: Int }
    @Test func modeOneIsColdOnceAndComparesTheBytesOfTheValuesInside() {
        let outer = { BigOneOuter(any: BigOne(a: 1, b: 2, c: 3, d: 4, e: 5)) }
        #expect(Self.cv(outer(), outer(), 0x101) == "ne")
        #expect(Self.cv(outer(), outer(), 0x101) == "eq")
        #expect(Self.cv(IndirectOne.a(1), IndirectOne.a(1), 0x101) == "ne")
        #expect(Self.cv(IndirectOne.a(1), IndirectOne.a(1), 0x101) == "eq")
        let top = { BigOneTop(a: 1, b: 2, c: 3, d: 4, e: 5) as any OneTop }
        #expect(Self.cv(top(), top(), 0x101) == "ne")
        #expect(Self.cv(top(), top(), 0x101) == "eq")
    }

    // MARK: - Rules and inputs (`out2/*.native.cold2.txt`, `g-*`)

    final class Counter { var runs = 0 }
    struct CountingObserver<V>: Rule {
        var source: Attribute<V>
        let counter: Counter
        var value: Int { counter.runs += 1; _ = source.value; return counter.runs }
    }
    struct Rule0<V>: Rule { var trigger: Attribute<Int>; let make: () -> V; var value: V { _ = trigger.value; return make() }
        static var comparisonMode: ComparisonMode { .bitwise } }
    struct Rule1<V>: Rule { var trigger: Attribute<Int>; let make: () -> V; var value: V { _ = trigger.value; return make() }
        static var comparisonMode: ComparisonMode { .indirect } }
    struct Rule2<V>: Rule { var trigger: Attribute<Int>; let make: () -> V; var value: V { _ = trigger.value; return make() } }
    struct Rule3<V>: Rule { var trigger: Attribute<Int>; let make: () -> V; var value: V { _ = trigger.value; return make() }
        static var comparisonMode: ComparisonMode { .equatableAlways } }

    /// A rule in `mode` producing `make()` on every step, observed by a rule of another type; `c` when the observer ran again.
    static func ruleSteps<V>(_ mode: Int, _ make: @escaping () -> V, steps: Int = 3) -> String {
        let graph = Graph(), subgraph = graph.makeSubgraph(), counter = Counter()
        let trigger = graph.withCurrent(subgraph) { Attribute(value: 0) }
        let observer = graph.withCurrent(subgraph) { () -> Attribute<Int> in
            let producer: Attribute<V>
            switch mode {
            case 0: producer = Attribute(Rule0(trigger: trigger, make: make))
            case 1: producer = Attribute(Rule1(trigger: trigger, make: make))
            case 2: producer = Attribute(Rule2(trigger: trigger, make: make))
            default: producer = Attribute(Rule3(trigger: trigger, make: make))
            }
            return Attribute(CountingObserver(source: producer, counter: counter))
        }
        _ = graph.value(of: observer)
        return (1...steps).map { i in
            let before = counter.runs
            graph.setValue(i, for: trigger)
            _ = graph.value(of: observer)
            return counter.runs != before ? "c" : "u"
        }.joined(separator: " ")
    }

    /// An input written with `make()` on every step.
    static func writeSteps<V>(_ make: @escaping () -> V, steps: Int = 3) -> String {
        let graph = Graph(), subgraph = graph.makeSubgraph(), counter = Counter()
        let input = graph.withCurrent(subgraph) { Attribute(value: make()) }
        let observer = graph.withCurrent(subgraph) { Attribute(CountingObserver(source: input, counter: counter)) }
        _ = graph.value(of: observer)
        return (1...steps).map { _ in
            let before = counter.runs
            graph.setValue(make(), for: input)
            _ = graph.value(of: observer)
            return counter.runs != before ? "c" : "u"
        }.joined(separator: " ")
    }

    struct RuleTwoStruct { var a: [Int] }
    struct RuleThreeStruct { var a: [Int] }
    struct InputStruct { var a: [Int] }
    @Test func aRuleOrAnInputOfANonEquatableStructComparesItsFieldsOnceWarm() {  // g-S1-r2, g-S1-r3, g-S1-w3: c u u
        #expect(Self.ruleSteps(2, { RuleTwoStruct(a: FieldLayoutComparisonTests.fresh()) }) == "c u u")
        #expect(Self.ruleSteps(3, { RuleThreeStruct(a: FieldLayoutComparisonTests.fresh()) }) == "c u u")
        #expect(Self.writeSteps({ InputStruct(a: FieldLayoutComparisonTests.fresh()) }) == "c u u")
    }

    struct RuleDynamic: Equatable { var a: [Int] }
    struct RuleExistential { var any: Any }
    struct InputDynamic: Equatable { var a: [Int] }
    struct InputExistential { var any: Any }
    @Test func aRuleOrAnInputWithAnExistentialFieldIsColdTwice() {  // g-S14-r2, g-S14-w3: c c u
        #expect(Self.ruleSteps(2, { RuleExistential(any: RuleDynamic(a: FieldLayoutComparisonTests.fresh())) }) == "c c u")
        #expect(Self.writeSteps({ InputExistential(any: InputDynamic(a: FieldLayoutComparisonTests.fresh())) }) == "c c u")
    }

    struct ModeOneBig { var a, b, c, d, e: Int }
    struct ModeOneOuter { var any: Any }
    indirect enum ModeOneIndirect { case a(Int); case b }
    @Test func aRuleInModeOneComparesExistentialAndIndirectValuesOnceWarm() {  // g-S30-r1, g-E31-r1: c u u
        #expect(Self.ruleSteps(1, { ModeOneOuter(any: ModeOneBig(a: 1, b: 2, c: 3, d: 4, e: 5)) }) == "c u u")
        #expect(Self.ruleSteps(1, { ModeOneIndirect.a(1) }) == "c u u")
    }

    struct ModeZeroBig { var a, b, c, d, e: Int }
    struct ModeZeroOuter { var any: Any }
    indirect enum ModeZeroIndirect { case a(Int); case b }
    @Test func aRuleInModeZeroComparesTheBoxes() {  // g-S30-r0, g-E31-r0: c c c
        #expect(Self.ruleSteps(0, { ModeZeroOuter(any: ModeZeroBig(a: 1, b: 2, c: 3, d: 4, e: 5)) }) == "c c c")
        #expect(Self.ruleSteps(0, { ModeZeroIndirect.a(1) }) == "c c c")
    }
}
