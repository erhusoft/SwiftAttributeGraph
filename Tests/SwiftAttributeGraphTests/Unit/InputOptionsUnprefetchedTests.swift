import Testing
@testable import SwiftAttributeGraph

/// Input options passed to `RuleContext` / `AnyRuleContext` `valueAndFlags(of:options:)` and `changedValue(of:options:)`, against
/// native AttributeGraph (macOS 15.8.3). `_AGGraphGetInputValue` (`0x1b1a6d834`) sends bit `4` to `_AGGraphGetValue`, which makes
/// no edge; otherwise `input_value_ref_slow` (`0x1b1a56e54`) stores `options & 1` (`inputOptionsUnprefetched`) in the edge and
/// `add_input` (`0x1b1a560d0`) creates it with that bit. `UpdateStack::update` (`0x1b1a4e51c`) does not bring a dirty source of
/// such an edge up to date before the reader: it runs the reader, which updates the source only if it reads it again.
///
/// `Q` is a rule of `u` whose value changes only when `u` reaches 10 (`u / 10`). `R` reads `Q` with options `k` through its own
/// context in every run from run 2 (`self`), once while idle (`idle`), or once from `S`, read by `R`'s run 2 (`upper`). Then
/// `u = 1` (`Q` dirty, same value), `u = 10` (`Q` changes), `R` runs without new reads, `u = 20`. Expected lines were printed by
/// the same operations on the native framework, in separate processes, Debug = Release, identical for the four APIs (probe `lim`,
/// family `o`; `st` is `valueState & 0x0B`; `vf` is `(value, flags)`, with `changedValue` as `changed ? 1 : 0`).
@Suite struct InputOptionsUnprefetchedTests {
    static let native: [String] = [
        "self|0|R1 R2 Q1 R:vf=(0,1) u1:stR=9 Q2 u10:stR=9 Q3 R3 R:vf=(1,1) R4 R:vf=(1,0) u20:stR=9 Q4 R5 R:vf=(2,1) runs=R5/Q4/S0",
        "self|1|R1 R2 Q1 R:vf=(0,1) u1:stR=9 R3 Q2 R:vf=(0,0) u10:stR=9 R4 Q3 R:vf=(1,1) R5 R:vf=(1,0) u20:stR=9 R6 Q4 R:vf=(2,1) runs=R6/Q4/S0",
        "self|2|R1 R2 Q1 R:vf=(0,1) u1:stR=9 Q2 u10:stR=9 Q3 R3 R:vf=(1,1) R4 R:vf=(1,0) u20:stR=9 Q4 R5 R:vf=(2,1) runs=R5/Q4/S0",
        "self|3|R1 R2 Q1 R:vf=(0,1) u1:stR=9 R3 Q2 R:vf=(0,0) u10:stR=9 R4 Q3 R:vf=(1,1) R5 R:vf=(1,0) u20:stR=9 R6 Q4 R:vf=(2,1) runs=R6/Q4/S0",
        "self|4|R1 R2 Q1 R:vf=(0,1) u1:stR=8 u10:stR=8 R3 Q2 R:vf=(1,1) u20:stR=8 runs=R3/Q2/S0",
        "self|5|R1 R2 Q1 R:vf=(0,1) u1:stR=8 u10:stR=8 R3 Q2 R:vf=(1,1) u20:stR=8 runs=R3/Q2/S0",
        "self|6|R1 R2 Q1 R:vf=(0,1) u1:stR=8 u10:stR=8 R3 Q2 R:vf=(1,1) u20:stR=8 runs=R3/Q2/S0",
        "self|7|R1 R2 Q1 R:vf=(0,1) u1:stR=8 u10:stR=8 R3 Q2 R:vf=(1,1) u20:stR=8 runs=R3/Q2/S0",
        "idle|0|R1 Q1 ext:vf=(0,0) R2 u1:stR=9 Q2 u10:stR=9 Q3 R3 R4 u20:stR=8 runs=R4/Q3/S0",
        "idle|1|R1 Q1 ext:vf=(0,0) R2 u1:stR=9 R3 u10:stR=8 R4 u20:stR=8 runs=R4/Q1/S0",
        "idle|2|R1 Q1 ext:vf=(0,0) R2 u1:stR=9 Q2 u10:stR=9 Q3 R3 R4 u20:stR=8 runs=R4/Q3/S0",
        "idle|3|R1 Q1 ext:vf=(0,0) R2 u1:stR=9 R3 u10:stR=8 R4 u20:stR=8 runs=R4/Q1/S0",
        "idle|4|R1 Q1 ext:vf=(0,1) R2 u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S0",
        "idle|5|R1 Q1 ext:vf=(0,1) R2 u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S0",
        "idle|6|R1 Q1 ext:vf=(0,1) R2 u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S0",
        "idle|7|R1 Q1 ext:vf=(0,1) R2 u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S0",
        "upper|0|R1 R2 Q1 S:vf=(0,1) u1:stR=9 Q2 u10:stR=9 Q3 R3 R4 u20:stR=8 runs=R4/Q3/S1",
        "upper|1|R1 R2 Q1 S:vf=(0,1) u1:stR=9 R3 u10:stR=8 R4 u20:stR=8 runs=R4/Q1/S1",
        "upper|2|R1 R2 Q1 S:vf=(0,1) u1:stR=9 Q2 u10:stR=9 Q3 R3 R4 u20:stR=8 runs=R4/Q3/S1",
        "upper|3|R1 R2 Q1 S:vf=(0,1) u1:stR=9 R3 u10:stR=8 R4 u20:stR=8 runs=R4/Q1/S1",
        "upper|4|R1 R2 Q1 S:vf=(0,1) u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S1",
        "upper|5|R1 R2 Q1 S:vf=(0,1) u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S1",
        "upper|6|R1 R2 Q1 S:vf=(0,1) u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S1",
        "upper|7|R1 R2 Q1 S:vf=(0,1) u1:stR=8 u10:stR=8 R3 u20:stR=8 runs=R3/Q1/S1",
    ]

    static let apis = ["valueAndFlags", "changedValue", "anyValueAndFlags", "anyChangedValue"]

    private final class State {
        var phase = 0, rRuns = 0, qRuns = 0, sRuns = 0
        var log: [String] = []
        var reader: Attribute<Int>?
    }

    @MainActor private static func read(_ q: Attribute<Int>, for reader: Attribute<Int>, options k: UInt32, api: String) -> String {
        let options = AGValueOptions(rawValue: k)
        switch api {
        case "changedValue":
            let r = RuleContext(attribute: reader).changedValue(of: q, options: options)
            return "(\(r.value),\(r.changed ? 1 : 0))"
        case "anyValueAndFlags":
            let r = AnyRuleContext(attribute: reader.identifier).valueAndFlags(of: q, options: options)
            return "(\(r.value),\(r.flags.rawValue))"
        case "anyChangedValue":
            let r = AnyRuleContext(attribute: reader.identifier).changedValue(of: q, options: options)
            return "(\(r.value),\(r.changed ? 1 : 0))"
        default:
            let r = RuleContext(attribute: reader).valueAndFlags(of: q, options: options)
            return "(\(r.value),\(r.flags.rawValue))"
        }
    }

    @MainActor static func run(place: String, k: UInt32, api: String) -> String {
        let graph = Graph()
        let s = State()
        func st(_ x: Attribute<Int>) -> UInt8 { graph.valueState(of: x).rawValue & 0x0B }
        let u = graph.makeInput(0), tick = graph.makeInput(0)
        let q = graph.makeRule { () -> Int in s.qRuns += 1; s.log.append("Q\(s.qRuns)"); return graph.value(of: u) / 10 }
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1
            if s.phase == 1 { s.log.append("S:vf=" + read(q, for: s.reader!, options: k, api: api)) }
            return 0
        }
        let r = graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
            s.rRuns += 1; _ = graph.value(of: tick); s.log.append("R\(s.rRuns)")
            if place == "self" && s.phase >= 1 { s.log.append("R:vf=" + read(q, for: ctx.attribute, options: k, api: api)) }
            if place == "upper" && s.phase == 1 { _ = graph.value(of: nested) }
            ctx.value = s.rRuns
        }
        s.reader = r
        _ = graph.value(of: r)
        s.phase = 1
        if place == "idle" { s.log.append("ext:vf=" + read(q, for: r, options: k, api: api)) }
        graph.setValue(1, for: tick); _ = graph.value(of: r)
        s.phase = 2
        graph.setValue(1, for: u); s.log.append("u1:stR=\(st(r))"); _ = graph.value(of: r)
        graph.setValue(10, for: u); s.log.append("u10:stR=\(st(r))"); _ = graph.value(of: r)
        graph.setValue(2, for: tick); _ = graph.value(of: r)
        graph.setValue(20, for: u); s.log.append("u20:stR=\(st(r))"); _ = graph.value(of: r)
        s.log.append("runs=R\(s.rRuns)/Q\(s.qRuns)/S\(s.sRuns)")
        return "\(place)|\(k)|" + s.log.joined(separator: " ")
    }

    @MainActor @Test(arguments: native, apis)
    func inputOptionsMatchNative(_ expected: String, _ api: String) {
        let f = expected.split(separator: "|")
        #expect(Self.run(place: String(f[0]), k: UInt32(f[1])!, api: api) == expected)
    }
}
