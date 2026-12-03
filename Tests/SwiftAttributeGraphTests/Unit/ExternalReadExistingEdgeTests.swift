import Testing
@testable import SwiftAttributeGraph

/// Explicit-reader reads (`RuleContext(attribute: X).changedValue(of: a)`) of an edge `a -> X` that already exists, against
/// native AttributeGraph (macOS 15.8.3). Natively `_AGGraphGetInputValue` / `input_value_ref_slow` set the edge's used bit `0x10`
/// and return its changed bit `0x8` without looking at versions; `UpdateStack::update` clears both when the reader's next run
/// ends (the current one if its body is active) and prunes an edge that was not used.
///
/// Each expected line was printed by the same operations on the native framework, in separate processes, Debug = Release
/// (probe `dn`; `st` is `valueState & 0x0B`: 9 dirty, 8 clean).
@Suite struct ExternalReadExistingEdgeTests {
    private final class State {
        var phase = 0, rRuns = 0, sRuns = 0
        var log: [String] = []
        var reader: Attribute<Int>?
    }

    @MainActor private static func cv(_ r: (value: Int, changed: Bool)) -> String { "(\(r.value),\(r.changed))" }

    // MARK: D-N2: the reread edge survives the reader's next run, as a new external edge does.

    /// `T` read `a` in its first run. The edge is read again for `T` while `T` is idle (`idle`; `idleChg`: `a` changed first),
    /// in prefetch (`prefetch`: from `S`, a dirty input of `T`, before `T`'s body) or from `S` read by `T`'s body (`body`).
    /// `T` then runs once without reading `a`: natively the edge survives that run, so writing `a` dirties `T`.
    static let nativeRereads: [String] = [
        "n2|idle|T1 ext:cv=(10,false) T2 afterRun2:stT=8 a30:stT=9 T3 T4 a40:stT=8 runs=T4/S0",
        "n2|idleChg|T1 ext:cv=(20,true) T2 afterRun2:stT=8 a30:stT=9 T3 T4 a40:stT=8 runs=T4/S0",
        "n2|prefetch|T1 S:stT=9:cv=(10,false) T2 afterRun2:stT=8 a30:stT=9 T3 T4 a40:stT=8 runs=T4/S2",
        "n2|body|T1 T2 S:stT=9:cv=(10,false) afterRun2:stT=8 a30:stT=9 T3 T4 a40:stT=8 runs=T4/S1",
    ]

    @MainActor static func reread(_ place: String) -> String {
        let graph = Graph()
        let a = graph.makeInput(10), tick = graph.makeInput(0), u = graph.makeInput(0)
        let s = State()
        func st(_ x: Attribute<Int>) -> UInt8 { graph.valueState(of: x).rawValue & 0x0B }
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1; _ = graph.value(of: u)
            if s.phase == 1 { s.log.append("S:stT=\(st(s.reader!)):cv=" + cv(RuleContext(attribute: s.reader!).changedValue(of: a))) }
            return 0
        }
        let t = graph.makeRule { () -> Int in
            s.rRuns += 1; _ = graph.value(of: tick)
            s.log.append("T\(s.rRuns)")
            if s.phase == 0 { _ = graph.value(of: a) }
            if place == "prefetch" || (place == "body" && s.phase == 1) { _ = graph.value(of: nested) }
            return s.rRuns
        }
        s.reader = t
        _ = graph.value(of: t)
        s.phase = 1
        switch place {
        case "idle": s.log.append("ext:cv=" + cv(RuleContext(attribute: t).changedValue(of: a))); graph.setValue(1, for: tick)
        case "idleChg":
            graph.setValue(20, for: a)
            s.log.append("ext:cv=" + cv(RuleContext(attribute: t).changedValue(of: a))); graph.setValue(1, for: tick)
        case "prefetch": graph.setValue(1, for: u); graph.setValue(1, for: tick)
        default: graph.setValue(1, for: tick)
        }
        _ = graph.value(of: t)
        s.phase = 2
        s.log.append("afterRun2:stT=\(st(t))")
        graph.setValue(30, for: a); s.log.append("a30:stT=\(st(t))"); _ = graph.value(of: t)
        graph.setValue(2, for: tick); _ = graph.value(of: t)
        graph.setValue(40, for: a); s.log.append("a40:stT=\(st(t))"); _ = graph.value(of: t)
        s.log.append("runs=T\(s.rRuns)/S\(s.sRuns)")
        return "n2|\(place)|" + s.log.joined(separator: " ")
    }

    @MainActor @Test(arguments: nativeRereads)
    func rereadOfAnExistingEdgeMatchesNative(_ expected: String) {
        let place = expected.split(separator: "|")[1]
        #expect(Self.reread(String(place)) == expected)
    }

    // MARK: D-N3: while the reader's run is active, the edge's changed flag is the one of that run.

    /// `R` read `a` in its first run (`aChg`: `a` changed before the second). In the second run, `S` asks
    /// `RuleContext(attribute: R).changedValue(of: a)` before or after `R`'s own `ctx.changedValue(of: a)` (`own`), or in
    /// prefetch (`S` is a dirty input of `R`); `self`: `R` builds `RuleContext(attribute: R)` in its own body (current frame).
    static let nativeActiveRun: [String] = [
        "n3|aChg=false|before|own=true|R1 R2 S:cv=(10,false) R:cv=(10,false) R:cv2=(10,false) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=false|after|own=true|R1 R2 R:cv=(10,false) S:cv=(10,false) R:cv2=(10,false) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=false|before|own=false|R1 R2 S:cv=(10,false) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=false|prefetch|own=true|R1 S:cv=(10,false) R2 R:cv=(10,false) R:cv2=(10,false) R3 a30:stR=8 runs=R3/S3",
        "n3|aChg=false|prefetch|own=false|R1 S:cv=(10,false) R2 R3 a30:stR=8 runs=R3/S3",
        "n3|aChg=false|self|own=false|R1 R2 Rself:cv=(10,false) R:cv2=(10,false) R3 a30:stR=8 runs=R3/S0",
        "n3|aChg=true|before|own=true|R1 R2 S:cv=(20,true) R:cv=(20,true) R:cv2=(20,true) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=true|after|own=true|R1 R2 R:cv=(20,true) S:cv=(20,true) R:cv2=(20,true) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=true|before|own=false|R1 R2 S:cv=(20,true) R3 a30:stR=8 runs=R3/S2",
        "n3|aChg=true|prefetch|own=true|R1 S:cv=(20,true) R2 R:cv=(20,true) R:cv2=(20,true) R3 a30:stR=8 runs=R3/S3",
        "n3|aChg=true|prefetch|own=false|R1 S:cv=(20,true) R2 R3 a30:stR=8 runs=R3/S3",
        "n3|aChg=true|self|own=false|R1 R2 Rself:cv=(20,true) R:cv2=(20,true) R3 a30:stR=8 runs=R3/S0",
    ]

    @MainActor static func activeRun(aChg: Bool, order: String, own: Bool) -> String {
        let graph = Graph()
        let a = graph.makeInput(10), tick = graph.makeInput(0), u = graph.makeInput(0)
        let s = State()
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1; _ = graph.value(of: u); _ = graph.value(of: tick)
            if s.phase == 1 { s.log.append("S:cv=" + cv(RuleContext(attribute: s.reader!).changedValue(of: a))) }
            return 0
        }
        let r = graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
            s.rRuns += 1; _ = graph.value(of: tick)
            s.log.append("R\(s.rRuns)")
            if s.phase == 0 { _ = graph.value(of: a); if order == "prefetch" { _ = graph.value(of: nested) } }
            if s.phase == 1 {
                if order == "before" || order == "prefetch" { _ = graph.value(of: nested) }
                if own { s.log.append("R:cv=" + cv(ctx.changedValue(of: a))) }
                if order == "self" { s.log.append("Rself:cv=" + cv(RuleContext(attribute: s.reader!).changedValue(of: a))) }
                if order == "after" { _ = graph.value(of: nested) }
                if own || order == "self" { s.log.append("R:cv2=" + cv(ctx.changedValue(of: a))) }
            }
            ctx.value = s.rRuns
        }
        s.reader = r
        _ = graph.value(of: r)
        if aChg { graph.setValue(20, for: a) }
        s.phase = 1; graph.setValue(1, for: tick); _ = graph.value(of: r)
        s.phase = 2; graph.setValue(2, for: tick); _ = graph.value(of: r)
        graph.setValue(30, for: a); s.log.append("a30:stR=\(graph.valueState(of: r).rawValue & 0x0B)"); _ = graph.value(of: r)
        s.log.append("runs=R\(s.rRuns)/S\(s.sRuns)")
        return "n3|aChg=\(aChg)|\(order)|own=\(own)|" + s.log.joined(separator: " ")
    }

    @MainActor @Test(arguments: nativeActiveRun)
    func explicitReadDuringTheReadersRunMatchesNative(_ expected: String) {
        let f = expected.split(separator: "|")
        let got = Self.activeRun(aChg: f[1] == "aChg=true", order: String(f[2]), own: f[3] == "own=true")
        #expect(got == expected)
    }
}
