import Testing
@testable import SwiftAttributeGraph

/// Reads of `WeakAttribute` and `OptionalAttribute` through `RuleContext`/`AnyRuleContext` subscripts (D-W1) and
/// `WeakAttribute.changedValue(options:)` outside a rule or with `noDependency` (D-W2), against native AttributeGraph
/// (macOS 15.8.3). Every expected value below was printed by the same operations run on the native framework, in separate
/// processes, Debug and Release (identical in both).
///
/// Native paths (Ghidra, base `0x1b1a44000`): the four subscripts (`RuleContext` `0x1b1a7bca4`/`0x1b1a7bd74`,
/// `AnyRuleContext` `0x1b1a7b368`/`0x1b1a7b42c`) resolve the weak with `_AGWeakAttributeGetAttribute` or test the optional
/// against `_AGAttributeNil`; when it is nil they return nil without calling the graph; otherwise they call
/// `_AGGraphGetInputValue(context.attribute, resolved, 0, T)`, as the `Attribute` subscript does.
/// `WeakAttribute.changedValue(options:)` (`0x1b1a709fc`) calls `_AGGraphGetWeakValue` (`0x1b1a6dd60`): a dead weak gives nil;
/// inside a rule without bit 4 it takes the input path of the running attribute; otherwise it calls `Graph::value_ref`, whose
/// `changed` is true when the read updates a rule that had no value or was dirty and changed.
@Suite struct RuleContextWeakOptionalParityTests {
    enum Kind: CaseIterable { case weak, optional }
    enum Owner { case own, other }
    enum Reader { case clean, dirty }
    enum Pattern { case n, e, ec }

    /// Native results for one cell of the subscript matrix; identical for `WeakAttribute` and `OptionalAttribute` and for
    /// `RuleContext` and `AnyRuleContext`.
    struct Row: CustomStringConvertible, Equatable, Sendable {
        let owner: Owner, reader: Reader, pattern: Pattern
        let values: [Int]
        let tRuns: Int, dRuns: Int, tRunsAfterChange: Int, dRunsAfterChange: Int
        init(_ owner: Owner, _ reader: Reader, _ pattern: Pattern, _ values: [Int],
             _ tRuns: Int, _ dRuns: Int, _ tAfter: Int, _ dAfter: Int) {
            self.owner = owner; self.reader = reader; self.pattern = pattern; self.values = values
            self.tRuns = tRuns; self.dRuns = dRuns; tRunsAfterChange = tAfter; dRunsAfterChange = dAfter
        }
        var description: String { "\(owner)/\(reader)/\(pattern)" }
    }

    /// `drv` (the evaluating rule) reads `a` through its own context or through the context of `t`, a rule that is not
    /// running. Natively the edge goes to the context's attribute: with `other`, `t` reruns after `a` changes and `drv`
    /// does not.
    static let native: [Row] = [
        .init(.own, .clean, .n, [1, 3], 1, 1, 1, 2),
        .init(.own, .clean, .e, [1, 1, 3], 1, 2, 1, 3),
        .init(.own, .clean, .ec, [1, 2, 3], 1, 2, 1, 3),
        .init(.own, .dirty, .n, [1, 3], 1, 1, 2, 2),
        .init(.own, .dirty, .e, [1, 1, 3], 1, 2, 2, 3),
        .init(.own, .dirty, .ec, [1, 2, 3], 1, 2, 2, 3),
        .init(.other, .clean, .n, [1], 1, 1, 2, 1),
        .init(.other, .clean, .e, [1, 1], 1, 2, 2, 2),
        .init(.other, .clean, .ec, [1, 2], 1, 2, 2, 2),
        .init(.other, .dirty, .n, [1], 1, 1, 2, 1),
        .init(.other, .dirty, .e, [1, 1], 1, 2, 2, 2),
        .init(.other, .dirty, .ec, [1, 2], 1, 2, 2, 2),
    ]

    private final class Counts { var t = 0, s = 0, d = 0, step = 0; var values: [Int] = [] }

    @MainActor static func read(_ kind: Kind, any: Bool, _ context: RuleContext<Int>, _ a: Attribute<Int>) -> Int? {
        switch (kind, any) {
        case (.weak, false): return context[WeakAttribute(a)]
        case (.weak, true): return AnyRuleContext(context)[WeakAttribute(a)]
        case (.optional, false): return context[OptionalAttribute(a)]
        case (.optional, true): return AnyRuleContext(context)[OptionalAttribute(a)]
        }
    }

    @MainActor static func run(_ row: Row, _ kind: Kind, any: Bool) -> Row {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10), tick = graph.makeInput(0)
        let c = Counts()
        let t = graph.makeRule { () -> Int in c.t += 1; return graph.value(of: b) }
        let drv = graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
            c.d += 1
            _ = graph.value(of: tick)
            if c.step > 0, let v = read(kind, any: any, row.owner == .own ? ctx : RuleContext(attribute: t), a) {
                c.values.append(v)
            }
            ctx.value = c.d
        }
        _ = graph.value(of: t)
        if row.reader == .dirty { graph.setValue(11, for: b) }
        func step(_ k: Int) { c.step = k; graph.setValue(k, for: tick); _ = graph.value(of: drv) }
        step(1)
        if row.pattern == .ec { graph.setValue(2, for: a) }
        if row.pattern != .n { step(2) }
        let tRuns = c.t, dRuns = c.d
        graph.setValue(3, for: a); _ = graph.value(of: t); _ = graph.value(of: drv)
        return Row(row.owner, row.reader, row.pattern, c.values, tRuns, dRuns, c.t, c.d)
    }

    @MainActor @Test(arguments: native)
    func ruleContextWeakSubscript(_ expected: Row) { #expect(Self.run(expected, .weak, any: false) == expected) }

    @MainActor @Test(arguments: native)
    func ruleContextOptionalSubscript(_ expected: Row) { #expect(Self.run(expected, .optional, any: false) == expected) }

    @MainActor @Test(arguments: native)
    func anyRuleContextWeakSubscript(_ expected: Row) { #expect(Self.run(expected, .weak, any: true) == expected) }

    @MainActor @Test(arguments: native)
    func anyRuleContextOptionalSubscript(_ expected: Row) { #expect(Self.run(expected, .optional, any: true) == expected) }

    /// Outside any update, a subscript read through `RuleContext(attribute: t)` adds the edge `a -> t` natively: `t` reruns
    /// when `a` changes (`tAfter = t + 1`), clean or dirty.
    @MainActor @Test(arguments: [(Kind.weak, false), (.weak, true), (.optional, false), (.optional, true)])
    func outsideUpdateRecordsEdgeOnContextAttribute(_ kind: Kind, _ any: Bool) {
        for dirty in [false, true] {
            let graph = Graph()
            let a = graph.makeInput(1), b = graph.makeInput(10)
            var tRuns = 0
            let t = graph.makeRule { () -> Int in tRuns += 1; return graph.value(of: b) }
            _ = graph.value(of: t)
            if dirty { graph.setValue(11, for: b) }
            let v = Self.read(kind, any: any, RuleContext(attribute: t), a)
            _ = graph.value(of: t)
            let before = tRuns
            graph.setValue(2, for: a); _ = graph.value(of: t)
            #expect(v == 1)
            #expect(before == (dirty ? 2 : 1))
            #expect(tRuns == before + 1, "native: a -> t edge; t reruns after a changes (dirty: \(dirty))")
        }
    }

    /// Nested evaluation: `drv` reads rule `s`, and `s` reads `a` through `RuleContext(attribute: t)`. Natively the edge
    /// goes to `t` only: after `a` changes `t` reruns and neither `s` nor `drv` does (runs `t/s/drv` = 2/1/1).
    @MainActor @Test(arguments: [(Kind.weak, false), (.weak, true), (.optional, false), (.optional, true)])
    func nestedReadGoesToContextAttribute(_ kind: Kind, _ any: Bool) {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10), tick = graph.makeInput(0)
        let c = Counts()
        let t = graph.makeRule { () -> Int in c.t += 1; return graph.value(of: b) }
        let s = graph.makeRule { () -> Int in
            c.s += 1; _ = graph.value(of: tick)
            return Self.read(kind, any: any, RuleContext(attribute: t), a) ?? -1
        }
        let drv = graph.makeRule { () -> Int in c.d += 1; return graph.value(of: s) }
        _ = graph.value(of: t); _ = graph.value(of: drv)
        #expect([c.t, c.s, c.d] == [1, 1, 1])
        graph.setValue(2, for: a); _ = graph.value(of: t); _ = graph.value(of: drv)
        #expect([c.t, c.s, c.d] == [2, 1, 1])
    }

    enum Empty: CaseIterable { case weakEmpty, weakDead, optionalNil }

    /// An empty or dead weak and a nil optional read as nil through any context, inside a rule or outside one, and leave
    /// the context's attribute alone (`t` does not rerun). Natively the subscripts do not call the graph in this case.
    @MainActor @Test(arguments: Empty.allCases, [false, true])
    func emptyReadsReturnNilWithoutTouchingTheReader(_ empty: Empty, _ any: Bool) {
        for inRule in [true, false] {
            let graph = Graph()
            let root = graph.makeSubgraph()
            let (b, tick) = graph.withCurrent(root) { (graph.makeInput(10), graph.makeInput(0)) }
            let child = graph.makeSubgraph(parent: root)
            let dead = WeakAttribute(graph.withCurrent(child) { graph.makeInput(7) })
            child.invalidate()
            let c = Counts()
            var values: [Int?] = []
            let t = graph.withCurrent(root) { graph.makeRule { () -> Int in c.t += 1; return graph.value(of: b) } }
            func readEmpty() -> Int? {
                let context = RuleContext(attribute: t)
                switch (empty, any) {
                case (.weakEmpty, false): return context[WeakAttribute<Int>()]
                case (.weakEmpty, true): return AnyRuleContext(context)[WeakAttribute<Int>()]
                case (.weakDead, false): return context[dead]
                case (.weakDead, true): return AnyRuleContext(context)[dead]
                case (.optionalNil, false): return context[OptionalAttribute<Int>()]
                case (.optionalNil, true): return AnyRuleContext(context)[OptionalAttribute<Int>()]
                }
            }
            let drv = graph.withCurrent(root) {
                graph.makeRule { () -> Int in
                    c.d += 1; _ = graph.value(of: tick)
                    if c.step > 0 { values.append(readEmpty()) }
                    return c.d
                }
            }
            _ = graph.value(of: t); _ = graph.value(of: drv)
            if inRule { c.step = 1; graph.setValue(1, for: tick); _ = graph.value(of: drv) } else { values.append(readEmpty()) }
            _ = graph.value(of: t)
            let tBefore = c.t
            graph.setValue(2, for: tick); _ = graph.value(of: t); _ = graph.value(of: drv)
            #expect(values == (inRule ? [nil, nil] : [nil]))
            #expect(tBefore == 1)
            #expect(c.t == 1)
            #expect(c.d == (inRule ? 3 : 2))
        }
    }

    // MARK: - D-W2: WeakAttribute.changedValue(options:)

    enum Source: CaseIterable { case input, ruleNoValue, ruleDirtyChanged, ruleDirtyCut }
    enum Place: CaseIterable { case outside, outsideNoDependency, ruleNoDependency, rule }

    /// Native `changed` for each read, in order (see ``runChangedValue(_:_:weak:)``), and runs.
    static func nativeChangedValue(_ source: Source, _ place: Place) -> (reads: [String], srcRuns: Int, dRuns: Int, dAfter: Int) {
        let inRule = place == .ruleNoDependency || place == .rule
        let d = { (n: Int) in inRule ? n : 1 }
        switch (source, place) {
        case (.input, .rule): return (["(100,true)", "(200,true)", "(200,false)", "(300,true)"], 0, 4, 5)
        case (.input, _): return (["(100,false)", "(200,false)", "(200,false)"], 0, d(4), d(4))
        case (.ruleNoValue, .rule): return (["(100,true)", "(100,false)", "(300,true)"], 2, 3, 4)
        case (.ruleNoValue, _): return (["(100,true)", "(100,false)"], 1, d(3), d(3))
        case (.ruleDirtyChanged, .rule): return (["(200,true)", "(200,false)", "(300,true)"], 3, 3, 4)
        case (.ruleDirtyChanged, _): return (["(200,true)", "(200,false)"], 2, d(3), d(3))
        case (.ruleDirtyCut, .rule): return (["(100,true)", "(100,false)", "(300,true)"], 3, 3, 4)
        case (.ruleDirtyCut, _): return (["(100,false)", "(100,false)"], 2, d(3), d(3))
        }
    }

    /// The source is an input `x` or a rule `x / 100 * 100`; the read is made outside a rule or inside `drv` (re-run by a
    /// `tick` write before each read). After the reads, `x` changes once more and `drv` is read.
    @MainActor static func runChangedValue(_ source: Source, _ place: Place, weak: Bool) -> (reads: [String], srcRuns: Int, dRuns: Int, dAfter: Int) {
        let graph = Graph()
        let x = graph.makeInput(100), tick = graph.makeInput(0)
        var srcRuns = 0
        let src = source == .input ? x : graph.makeRule { () -> Int in srcRuns += 1; return graph.value(of: x) / 100 * 100 }
        let noDependency = place == .outsideNoDependency || place == .ruleNoDependency
        func read() -> String {
            let result = weak
                ? WeakAttribute(src).changedValue(options: noDependency ? .noDependency : [])
                : OptionalAttribute(src).changedValue(options: noDependency ? AGValueOptions(rawValue: 4) : [])
            return result.map { "(\($0.value),\($0.changed))" } ?? "nil"
        }
        let inRule = place == .ruleNoDependency || place == .rule
        var reads: [String] = []
        var dRuns = 0, step = 0
        let drv = graph.makeRule { () -> Int in dRuns += 1; _ = graph.value(of: tick); if step > 0 { reads.append(read()) }; return dRuns }
        _ = graph.value(of: drv)
        func probe() {
            if inRule { step += 1; graph.setValue(step, for: tick); _ = graph.value(of: drv) } else { reads.append(read()) }
        }
        switch source {
        case .input: probe(); graph.setValue(200, for: x); probe(); probe()
        case .ruleNoValue: probe(); probe()
        case .ruleDirtyChanged: _ = graph.value(of: src); graph.setValue(200, for: x); probe(); probe()
        case .ruleDirtyCut: _ = graph.value(of: src); graph.setValue(150, for: x); probe(); probe()
        }
        let d0 = dRuns
        graph.setValue(300, for: x); _ = graph.value(of: drv)
        return (reads, srcRuns, d0, dRuns)
    }

    @MainActor @Test(arguments: Source.allCases, Place.allCases)
    func weakChangedValueMatchesNative(_ source: Source, _ place: Place) {
        let got = Self.runChangedValue(source, place, weak: true), want = Self.nativeChangedValue(source, place)
        #expect(got.reads == want.reads)
        #expect([got.srcRuns, got.dRuns, got.dAfter] == [want.srcRuns, want.dRuns, want.dAfter])
    }

    /// Control: `OptionalAttribute.changedValue(options:)` (native `_AGGraphGetValue`) gives the same results.
    @MainActor @Test(arguments: Source.allCases, Place.allCases)
    func optionalChangedValueMatchesNative(_ source: Source, _ place: Place) {
        let got = Self.runChangedValue(source, place, weak: false), want = Self.nativeChangedValue(source, place)
        #expect(got.reads == want.reads)
        #expect([got.srcRuns, got.dRuns, got.dAfter] == [want.srcRuns, want.dRuns, want.dAfter])
    }

    // MARK: - D-W3: RuleContext.changedValue(of: WeakAttribute) (local extension, no native counterpart)

    /// Neither the native binary nor its `.swiftinterface` has `RuleContext.changedValue(of: WeakAttribute)` or the
    /// `OptionalAttribute` overload, so there is nothing native to match. The engine keeps both as local extensions and
    /// makes them agree with each other and with `changedValue(of: Attribute)` for a live/present target: same value,
    /// same `changed`, edge on the context's attribute. This is consistency, not demonstrated native parity.
    @MainActor @Test(arguments: [Owner.own, .other], [Reader.clean, .dirty])
    func contextChangedValueOfWeakAgreesWithOptionalAndAttribute(_ owner: Owner, _ reader: Reader) {
        enum Via { case attribute, weak, optional }
        func run(_ via: Via) -> [String] {
            let graph = Graph()
            let a = graph.makeInput(1), b = graph.makeInput(10), tick = graph.makeInput(0)
            let c = Counts()
            var log: [String] = []
            let t = graph.makeRule { () -> Int in c.t += 1; return graph.value(of: b) }
            let drv = graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
                c.d += 1
                _ = graph.value(of: tick)
                if c.step > 0 {
                    let context = owner == .own ? ctx : RuleContext(attribute: t)
                    let r: (value: Int, changed: Bool)? = switch via {
                    case .attribute: context.changedValue(of: a)
                    case .weak: context.changedValue(of: WeakAttribute(a))
                    case .optional: context.changedValue(of: OptionalAttribute(a))
                    }
                    log.append(r.map { "(\($0.value),\($0.changed))" } ?? "nil")
                }
                ctx.value = c.d
            }
            _ = graph.value(of: t)
            if reader == .dirty { graph.setValue(11, for: b) }
            for k in 1...3 {
                if k == 3 { graph.setValue(2, for: a) }
                c.step = k; graph.setValue(k, for: tick); _ = graph.value(of: drv)
            }
            graph.setValue(3, for: a); _ = graph.value(of: t); _ = graph.value(of: drv)
            return log + ["t=\(c.t)", "d=\(c.d)"]
        }
        let attribute = run(.attribute)
        #expect(run(.weak) == attribute)
        #expect(run(.optional) == attribute)
    }

    @MainActor @Test func contextChangedValueOfEmptyOrDeadWeakIsNil() {
        let graph = Graph()
        let child = graph.makeSubgraph()
        let dead = WeakAttribute(graph.withCurrent(child) { graph.makeInput(7) })
        child.invalidate()
        let t = graph.makeRule { 0 }
        let context = RuleContext(attribute: t)
        #expect(context.changedValue(of: dead) == nil)
        #expect(context.changedValue(of: WeakAttribute<Int>()) == nil)
        #expect(context.changedValue(of: OptionalAttribute<Int>()) == nil)
    }

    @MainActor @Test func deadWeakChangedValueIsNil() {
        let graph = Graph()
        let child = graph.makeSubgraph()
        let weak = WeakAttribute(graph.withCurrent(child) { graph.makeInput(7) })
        child.invalidate()
        #expect(weak.changedValue() == nil)
        #expect(weak.changedValue(options: .noDependency) == nil)
        #expect(WeakAttribute<Int>().changedValue() == nil)
    }
}
