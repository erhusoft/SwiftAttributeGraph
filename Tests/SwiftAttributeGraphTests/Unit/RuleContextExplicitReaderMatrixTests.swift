import Testing
@testable import SwiftAttributeGraph

/// Matrix of external reads made through `RuleContext` (`changedValue(of:)`, `valueAndFlags(of:)`, subscript) against native
/// AttributeGraph (macOS 15.8.3, `_AGGraphGetInputValue` `0x1b1a6d834` -> `Graph::input_value_ref_slow` `0x1b1a56e54` ->
/// `Graph::add_input` `0x1b1a560d0`). Every row was measured natively and in the engine, Debug and Release (identical in both).
///
/// Cells: the context belongs to the evaluating rule (`own`) or to another rule `t` that is not running (`other`); the reader
/// `t` is clean or dirty; one read (`n`), a second read with no source change (`e`) or with a source change in between (`ec`).
/// Native puts the edge on the reader the context names, flags a new edge as changed only when that reader is dirty, and a
/// repeated read does not clear the flag. Not covered here: a non-direct reader (indirect attribute), which aborts natively
/// (exit 134, message unmeasured) while the engine accepts it.
@Suite struct RuleContextExplicitReaderMatrixTests {
    enum Api { case cv, vf, sub }
    enum Owner { case own, other }
    enum Reader { case clean, dirty }
    enum Pattern { case n, e, ec }

    struct Row: CustomStringConvertible, Equatable {
        let api: Api, owner: Owner, reader: Reader, pattern: Pattern
        /// `changed` returned by each external read (empty for the subscript, which reports no flag).
        let flags: [Bool]
        let tRuns: Int, dRuns: Int, tRunsAfterChange: Int, dRunsAfterChange: Int
        init(_ api: Api, _ owner: Owner, _ reader: Reader, _ pattern: Pattern, _ flags: [Bool],
             _ tRuns: Int, _ dRuns: Int, _ tAfter: Int, _ dAfter: Int) {
            self.api = api; self.owner = owner; self.reader = reader; self.pattern = pattern; self.flags = flags
            self.tRuns = tRuns; self.dRuns = dRuns; tRunsAfterChange = tAfter; dRunsAfterChange = dAfter
        }
        var description: String { "\(api)/\(owner)/\(reader)/\(pattern)" }
        var key: String { description }
    }

    /// Native results, measured with `_AGGraphGetInputValue` through `RuleContext`.
    static let native: [Row] = [
        .init(.cv, .own, .clean, .n, [true], 1, 1, 1, 2),
        .init(.cv, .own, .clean, .e, [true, false], 1, 2, 1, 3),
        .init(.cv, .own, .clean, .ec, [true, true], 1, 2, 1, 3),
        .init(.cv, .own, .dirty, .n, [true], 1, 1, 2, 2),
        .init(.cv, .own, .dirty, .e, [true, false], 1, 2, 2, 3),
        .init(.cv, .own, .dirty, .ec, [true, true], 1, 2, 2, 3),
        .init(.cv, .other, .clean, .n, [false], 1, 1, 2, 1),
        .init(.cv, .other, .clean, .e, [false, false], 1, 2, 2, 2),
        .init(.cv, .other, .clean, .ec, [false, true], 1, 2, 2, 2),
        .init(.cv, .other, .dirty, .n, [true], 1, 1, 2, 1),
        .init(.cv, .other, .dirty, .e, [true, true], 1, 2, 2, 2),
        .init(.cv, .other, .dirty, .ec, [true, true], 1, 2, 2, 2),
        .init(.vf, .own, .clean, .n, [true], 1, 1, 1, 2),
        .init(.vf, .own, .clean, .e, [true, false], 1, 2, 1, 3),
        .init(.vf, .own, .clean, .ec, [true, true], 1, 2, 1, 3),
        .init(.vf, .own, .dirty, .n, [true], 1, 1, 2, 2),
        .init(.vf, .own, .dirty, .e, [true, false], 1, 2, 2, 3),
        .init(.vf, .own, .dirty, .ec, [true, true], 1, 2, 2, 3),
        .init(.vf, .other, .clean, .n, [false], 1, 1, 2, 1),
        .init(.vf, .other, .clean, .e, [false, false], 1, 2, 2, 2),
        .init(.vf, .other, .clean, .ec, [false, true], 1, 2, 2, 2),
        .init(.vf, .other, .dirty, .n, [true], 1, 1, 2, 1),
        .init(.vf, .other, .dirty, .e, [true, true], 1, 2, 2, 2),
        .init(.vf, .other, .dirty, .ec, [true, true], 1, 2, 2, 2),
        .init(.sub, .own, .clean, .n, [], 1, 1, 1, 2),
        .init(.sub, .own, .clean, .e, [], 1, 2, 1, 3),
        .init(.sub, .own, .clean, .ec, [], 1, 2, 1, 3),
        .init(.sub, .own, .dirty, .n, [], 1, 1, 2, 2),
        .init(.sub, .own, .dirty, .e, [], 1, 2, 2, 3),
        .init(.sub, .own, .dirty, .ec, [], 1, 2, 2, 3),
        .init(.sub, .other, .clean, .n, [], 1, 1, 2, 1),
        .init(.sub, .other, .clean, .e, [], 1, 2, 2, 2),
        .init(.sub, .other, .clean, .ec, [], 1, 2, 2, 2),
        .init(.sub, .other, .dirty, .n, [], 1, 1, 2, 1),
        .init(.sub, .other, .dirty, .e, [], 1, 2, 2, 2),
        .init(.sub, .other, .dirty, .ec, [], 1, 2, 2, 2),
    ]

    private final class State { var t = 0, d = 0, step = 0; var flags: [Bool] = [] }

    /// Same scenario as the native probe: `drv` (the evaluating rule) reads `a` through a context, `t` reads `b`.
    @MainActor static func run(_ row: Row, any: Bool = false) -> Row {
        let graph = Graph()
        let a = graph.makeInput(1), b = graph.makeInput(10), tick = graph.makeInput(0)
        let s = State()
        let t = graph.makeRule { () -> Int in s.t += 1; return b.value }
        func read(_ c: RuleContext<Int>) {
            if any {
                let c = AnyRuleContext(c)
                switch row.api {
                case .cv: s.flags.append(c.changedValue(of: a).changed)
                case .vf: s.flags.append(c.valueAndFlags(of: a).flags.contains(.changed))
                case .sub: _ = c[a]
                }
                return
            }
            switch row.api {
            case .cv: s.flags.append(c.changedValue(of: a).changed)
            case .vf: s.flags.append(c.valueAndFlags(of: a).flags.contains(.changed))
            case .sub: _ = c[a]
            }
        }
        let drv = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            s.d += 1
            _ = tick.value
            if s.step > 0 { read(row.owner == .own ? c : RuleContext(attribute: t)) }
            c.value = s.d
        }
        _ = graph.value(of: t)
        if row.reader == .dirty { graph.setValue(11, for: b) }
        func step(_ k: Int) { s.step = k; graph.setValue(k, for: tick); _ = graph.value(of: drv) }
        step(1)
        if row.pattern == .ec { graph.setValue(2, for: a) }
        if row.pattern != .n { step(2) }
        let tRuns = s.t, dRuns = s.d, flags = s.flags
        graph.setValue(3, for: a); _ = graph.value(of: t); _ = graph.value(of: drv)
        return Row(row.api, row.owner, row.reader, row.pattern, flags, tRuns, dRuns, s.t, s.d)
    }

    /// Cells where the context names the evaluating rule: the engine matches native in all of them.
    @MainActor @Test(arguments: native.filter { $0.owner == .own })
    func ownContextMatchesNative(_ expected: Row) {
        #expect(Self.run(expected) == expected)
    }

    /// Cells where the context names another rule: native registers the edge on that rule (`t` reruns after the change, the
    /// evaluating rule does not) and `changed` is the edge's own flag.
    @MainActor @Test(arguments: native.filter { $0.owner == .other })
    func otherContextMatchesNative(_ expected: Row) {
        #expect(Self.run(expected) == expected)
    }

    /// `AnyRuleContext` makes the same native call (`_AGGraphGetInputValue`) for `changedValue`, `valueAndFlags` and the
    /// subscript, and gave the same results as `RuleContext` in every cell (probe `rm` with `acv`, `avf`, `asub`; Debug = Release).
    @MainActor @Test(arguments: native.filter { $0.owner == .own })
    func anyOwnContextMatchesNative(_ expected: Row) {
        #expect(Self.run(expected, any: true) == expected)
    }

    @MainActor @Test(arguments: native.filter { $0.owner == .other })
    func anyOtherContextMatchesNative(_ expected: Row) {
        #expect(Self.run(expected, any: true) == expected)
    }
}
