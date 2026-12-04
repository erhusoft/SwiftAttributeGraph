import Testing
@testable import SwiftAttributeGraph

/// Native places the body of a rule after its node, and the value of a rule or an input in the page, with the size and alignment of
/// the native type. The attribute types are smaller natively: `AnyAttribute`, `Attribute`, `IndirectAttribute`, `OptionalAttribute`,
/// `AnyOptionalAttribute`, `RuleContext` and `AnyRuleContext` are 4 bytes aligned to 4, and `WeakAttribute` and `AnyWeakAttribute` 8
/// bytes aligned to 4, none with extra inhabitants; in the engine they are 8 to 25 bytes aligned to 8. A body or value that holds one is
/// laid out as Swift lays out the native type.
///
/// Every expectation is `MemoryLayout` of the same declaration compiled against native AttributeGraph on macOS 15.8.3 (a pointer past
/// 128 bytes), Debug and Release equal (`layouts` in `tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`), and
/// `body-size` and `body-border` the identifiers native gives.
@Suite struct NativeBodyLayoutTests {
    struct LIntAttr { var a: Int; var b: Attribute<Int> }
    struct LAttrInt8 { var a: Attribute<Int>; var b: Int8 }
    struct LInt8Attr { var a: Int8; var b: Attribute<Int> }
    struct LThreeAttrs { var a: Attribute<Int>; var b: Attribute<Int>; var c: Attribute<Int> }
    struct LInner { var a: Attribute<Int>; var b: UInt8 }
    struct LNested { var inner: LInner; var c: UInt8 }
    struct LOptional { var a: Attribute<Int>?; var b: UInt8 }
    struct LWeak { var a: WeakAttribute<Int>; var b: UInt8 }
    struct LOptAttr { var a: OptionalAttribute<Int>; var b: UInt8 }
    struct LTuple { var t: (Attribute<Int>, UInt16); var c: UInt8 }
    struct LArray { var a: [Attribute<Int>]; var b: UInt8 }
    enum LEnum { case one(Attribute<Int>), two }
    struct LWithEnum { var e: LEnum; var b: UInt8 }
    struct LGeneric<T> { var t: T; var b: UInt8 }
    struct LIndirect { var a: IndirectAttribute<Int>; var b: UInt8 }
    struct LClosure { var a: Attribute<Int>; var f: (Int) -> Int }
    enum LMultiSmall { case a(Attribute<Int>), b(Int8) }
    enum LMultiTwo { case a(Attribute<Int>), b(Attribute<Int>), c }
    enum LMultiWide { case a(Attribute<Int>), b(Int) }
    struct LBoolAttr { var a: Attribute<Int>; var b: Bool }
    enum LManyEmpty { case a(Attribute<Int>), b, c, d }
    struct LWeakPair { var w: WeakAttribute<Int>; var a: Attribute<Int> }
    final class LReference {}
    indirect enum LList { case node(Attribute<Int>, LList), end }
    enum LIndirectCase { case a(Attribute<Int>); indirect case b(Attribute<Int>, Int) }
    enum LAttrOrClass { case a(Attribute<Int>), b(LReference) }
    enum LGenericMulti<T> { case a(T), b(LReference) }
    enum LAttrOrBool { case a(Attribute<Int>), b(Bool) }
    typealias LDeep = LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<LGeneric<Attribute<Int>>>>>>>>>>>>>
    struct LBig { var a: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int); var b: Attribute<Int> }
    struct LBorder { var a: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int); var b: Attribute<Int>; var c: Attribute<Int> }

    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let type: Any.Type
        let size: Int
        let alignment: Int
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "AnyAttribute", type: AnyAttribute.self, size: 4, alignment: 4),
        Case(name: "Attribute<Int>", type: Attribute<Int>.self, size: 4, alignment: 4),
        Case(name: "Attribute<Int>?", type: Attribute<Int>?.self, size: 5, alignment: 4),
        Case(name: "AnyAttribute?", type: AnyAttribute?.self, size: 5, alignment: 4),
        Case(name: "WeakAttribute<Int>", type: WeakAttribute<Int>.self, size: 8, alignment: 4),
        Case(name: "AnyWeakAttribute", type: AnyWeakAttribute.self, size: 8, alignment: 4),
        Case(name: "WeakAttribute<Int>?", type: WeakAttribute<Int>?.self, size: 9, alignment: 4),
        Case(name: "OptionalAttribute<Int>", type: OptionalAttribute<Int>.self, size: 4, alignment: 4),
        Case(name: "AnyOptionalAttribute", type: AnyOptionalAttribute.self, size: 4, alignment: 4),
        Case(name: "IndirectAttribute<Int>", type: IndirectAttribute<Int>.self, size: 4, alignment: 4),
        Case(name: "LIntAttr", type: LIntAttr.self, size: 12, alignment: 8),
        Case(name: "LAttrInt8", type: LAttrInt8.self, size: 5, alignment: 4),
        Case(name: "LInt8Attr", type: LInt8Attr.self, size: 8, alignment: 4),
        Case(name: "LThreeAttrs", type: LThreeAttrs.self, size: 12, alignment: 4),
        Case(name: "LNested", type: LNested.self, size: 6, alignment: 4),
        Case(name: "LOptional", type: LOptional.self, size: 6, alignment: 4),
        Case(name: "LWeak", type: LWeak.self, size: 9, alignment: 4),
        Case(name: "LOptAttr", type: LOptAttr.self, size: 5, alignment: 4),
        Case(name: "LTuple", type: LTuple.self, size: 7, alignment: 4),
        Case(name: "LArray", type: LArray.self, size: 9, alignment: 8),
        Case(name: "LEnum", type: LEnum.self, size: 5, alignment: 4),
        Case(name: "LWithEnum", type: LWithEnum.self, size: 6, alignment: 4),
        Case(name: "LGeneric<Attribute<Int>>", type: LGeneric<Attribute<Int>>.self, size: 5, alignment: 4),
        Case(name: "LIndirect", type: LIndirect.self, size: 5, alignment: 4),
        Case(name: "LClosure", type: LClosure.self, size: 24, alignment: 8),
        Case(name: "Focus<Int,Int>", type: Focus<Int, Int>.self, size: 16, alignment: 8),
        Case(name: "Map<Int,Int>", type: Map<Int, Int>.self, size: 24, alignment: 8),
        Case(name: "Attribute<Int>??", type: Attribute<Int>??.self, size: 6, alignment: 4),
        Case(name: "LMultiSmall", type: LMultiSmall.self, size: 5, alignment: 4),
        Case(name: "LMultiTwo", type: LMultiTwo.self, size: 5, alignment: 4),
        Case(name: "LMultiWide", type: LMultiWide.self, size: 9, alignment: 8),
        Case(name: "LBoolAttr?", type: LBoolAttr?.self, size: 5, alignment: 4),
        Case(name: "LBoolAttr", type: LBoolAttr.self, size: 5, alignment: 4),
        Case(name: "LManyEmpty", type: LManyEmpty.self, size: 5, alignment: 4),
        Case(name: "LWeakPair", type: LWeakPair.self, size: 12, alignment: 4),
        Case(name: "LWeakPair?", type: LWeakPair?.self, size: 13, alignment: 4),
        Case(name: "RuleContext<Int>", type: RuleContext<Int>.self, size: 4, alignment: 4),
        Case(name: "AnyRuleContext", type: AnyRuleContext.self, size: 4, alignment: 4),
        Case(name: "(Attribute<Int>,Int8)", type: (Attribute<Int>, Int8).self, size: 5, alignment: 4),
        Case(name: "LMultiSmall?", type: LMultiSmall?.self, size: 5, alignment: 4),
        Case(name: "LMultiTwo?", type: LMultiTwo?.self, size: 5, alignment: 4),
        Case(name: "OptionalAttribute<Int>?", type: OptionalAttribute<Int>?.self, size: 5, alignment: 4),
        Case(name: "AnyOptionalAttribute?", type: AnyOptionalAttribute?.self, size: 5, alignment: 4),
        Case(name: "RuleContext<Int>?", type: RuleContext<Int>?.self, size: 5, alignment: 4),
        Case(name: "IndirectAttribute<Int>?", type: IndirectAttribute<Int>?.self, size: 5, alignment: 4),
        Case(name: "LList", type: LList.self, size: 8, alignment: 8),
        Case(name: "LGenericMulti<Attribute<Int>>", type: LGenericMulti<Attribute<Int>>.self, size: 9, alignment: 8),
        Case(name: "LGenericMulti<Attribute<Int>>?", type: LGenericMulti<Attribute<Int>>?.self, size: 9, alignment: 8),
        Case(name: "LAttrOrBool", type: LAttrOrBool.self, size: 5, alignment: 4),
        Case(name: "LDeep", type: LDeep.self, size: 16, alignment: 4),
        Case(name: "LBig", type: LBig.self, size: 8, alignment: 8),          // 132 bytes natively: kept apart, behind a pointer
        Case(name: "LBorder", type: LBorder.self, size: 128, alignment: 8),  // 128 natively, 136 here: kept in the node
    ]

    private static func layout<T>(_: T.Type) -> (size: Int, alignment: Int) { nativeBodyLayout(of: T.self) }

    @Test(arguments: cases) func aTypeHasTheSizeAndAlignmentOfItsNativeDeclaration(_ c: Case) {
        let measured = Self.layout(c.type)
        #expect(measured.size == c.size)
        #expect(measured.alignment == c.alignment)
    }

    /// A non-generic enum with several payload cases whose payloads share spare bits: the compiler puts the tag in the spare bits of the
    /// reference and the enum is 8 bytes natively; the engine adds a tag byte, as the runtime does for a generic enum
    /// (`LGenericMulti<Attribute<Int>>` is 9 bytes on both sides). The spare bits of a type are not in its metadata.
    static let spareBitCases: [Case] = [
        Case(name: "LAttrOrClass", type: LAttrOrClass.self, size: 8, alignment: 8),
        Case(name: "LAttrOrClass?", type: LAttrOrClass?.self, size: 8, alignment: 8),
        Case(name: "LIndirectCase", type: LIndirectCase.self, size: 8, alignment: 8),
    ]

    @Test(arguments: spareBitCases) func anEnumThatPutsItsTagInSpareBitsIsNotModeled(_ c: Case) {
        withKnownIssue("the spare bits of the payloads are not modeled: 9 bytes instead of 8") {
            #expect(Self.layout(c.type).size == c.size)
        }
        #expect(Self.layout(c.type).alignment == c.alignment)
    }

    struct IntThenAttribute: Rule {
        var key: Int
        var inp: Attribute<Int>
        var value: Int { inp.value &+ key }
    }

    @Test func aBodyWithAnAttributeTakesItsNativeRoomInThePage() {  // body-size
        let graph = Graph()
        let s0 = Subgraph(graph: graph)
        let token = graph.observe(s0, onInvalidate: {})
        let inp = s0.apply { Attribute(value: 5) }
        let r = s0.apply { Attribute(IntThenAttribute(key: 1, inp: inp)) }
        let next = s0.apply { Attribute(value: 9) }
        #expect([inp.erased, r.erased, next.erased].map(graph.nativeOffset) == [560, 600, 644])
        withExtendedLifetime(token) {}
    }

    struct BorderRule: Rule {
        var pad: (Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int, Int)
        var inp: Attribute<Int>
        var other: Attribute<Int>
        var value: Int { inp.value &+ pad.0 }
    }

    @Test func aBodyOf128BytesNativelyStaysInTheNode() {  // body-border
        let graph = Graph()
        let s0 = Subgraph(graph: graph)
        let token = graph.observe(s0, onInvalidate: {})
        let inp = s0.apply { Attribute(value: 5) }
        let r = s0.apply { Attribute(BorderRule(pad: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0), inp: inp, other: inp)) }
        let next = s0.apply { Attribute(value: 9) }
        #expect([inp.erased, r.erased, next.erased].map(graph.nativeOffset) == [560, 600, 760])
        withExtendedLifetime(token) {}
    }

    struct RawRule: Rule, Hashable {
        var inp: Attribute<Int>
        var key: Int
        var value: Int { inp.value &+ key }
    }

    struct RawBorderRule: Rule, Hashable {
        var pad: Int
        var p1 = 0, p2 = 0, p3 = 0, p4 = 0, p5 = 0, p6 = 0, p7 = 0, p8 = 0, p9 = 0, p10 = 0, p11 = 0, p12 = 0, p13 = 0, p14 = 0
        var inp: Attribute<Int>
        var other: Attribute<Int>
        var value: Int { inp.value &+ pad }
    }

    /// Makes a cached entry of `make(inp)` through `cachedValue` or through the raw `_cachedValue`, then two inputs; returns their
    /// identifiers.
    private func cachedEntry<R: Rule & Hashable>(raw: Bool, _ make: (Attribute<Int>) -> R) -> [UInt32] where R.Value == Int {
        let graph = Graph()
        let s0 = Subgraph(graph: graph)
        let token = graph.observe(s0, onInvalidate: {})
        let inp = s0.apply { Attribute(value: 5) }
        var rule = make(inp)
        let value: Int
        if raw {
            let hash = rule.hashValue
            value = s0.apply {
                withUnsafePointer(to: &rule) { ptr in
                    R._cachedValue(options: [], owner: nil, hashValue: hash, bodyPtr: UnsafeRawPointer(ptr), update: { R._update }).pointee
                }
            }
        } else {
            value = s0.apply { rule.cachedValue(options: [], owner: nil) }
        }
        #expect(value == 6)
        let next = s0.apply { Attribute(value: 9) }
        let next2 = s0.apply { Attribute(value: 10) }
        withExtendedLifetime(token) {}
        return [inp.erased, next.erased, next2.erased].map(graph.nativeOffset)
    }

    /// The raw path (`Rule._cachedValue`) puts the rule in the node as its body, as the typed path does: native places both entries the
    /// same way (`cached-body`, `raw-cached-body`, `cached-border`, `raw-cached-border` in `min`).
    @Test func aRawCachedEntryKeepsItsRuleAsItsBody() {
        #expect(cachedEntry(raw: false) { RawRule(inp: $0, key: 1) } == [560, 1048, 1088])
        #expect(cachedEntry(raw: true) { RawRule(inp: $0, key: 1) } == [560, 1048, 1088])
    }

    @Test func aRawCachedEntryOf128BytesNativelyKeepsItsRuleInTheNode() {
        #expect(cachedEntry(raw: false) { RawBorderRule(pad: 1, inp: $0, other: $0) } == [560, 1240, 1280])
        #expect(cachedEntry(raw: true) { RawBorderRule(pad: 1, inp: $0, other: $0) } == [560, 1240, 1280])
    }

    /// Native names the rule as the body of a raw cached entry: `_bodyType` is the rule's type and `_bodyPointer` points to the copy of
    /// the rule the node keeps (`raw-cached-type` in `min`, Debug and Release).
    @Test func aRawCachedEntryNamesItsRuleAsItsBody() {
        let graph = Graph()
        let s0 = Subgraph(graph: graph)
        let token = graph.observe(s0, onInvalidate: {})
        let inp = s0.apply { Attribute(value: 5) }
        var rule = RawRule(inp: inp, key: 7)
        let hash = rule.hashValue
        var seen: AnyAttribute?
        let value = s0.apply {
            withUnsafePointer(to: &rule) { ptr in
                RawRule._cachedValue(options: [], owner: nil, hashValue: hash, bodyPtr: UnsafeRawPointer(ptr), update: {
                    { body, attribute in
                        seen = attribute
                        RawRule._update(body, attribute: attribute)
                    }
                }).pointee
            }
        }
        #expect(value == 12)
        let entry = try! #require(seen)
        #expect(ObjectIdentifier(entry._bodyType) == ObjectIdentifier(RawRule.self))
        #expect(entry._bodyPointer.assumingMemoryBound(to: RawRule.self).pointee.key == 7)
        withExtendedLifetime(token) {}
    }
}
