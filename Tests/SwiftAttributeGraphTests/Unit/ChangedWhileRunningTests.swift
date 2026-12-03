import Testing
@testable import SwiftAttributeGraph

/// D-L3: a source of a rule changes while the rule runs, against native AttributeGraph (macOS 15.8.3).
///
/// Native `value_set_internal` (`0x1b1a54bb4`) and `_AGGraphSetOutputValue` (`0x1b1a6e26c`) store a value that differs from the old one
/// (`LayoutDescriptor::compare`) and set the changed bit `0x8` on the edge of every reader of the node, running or not; `mark_changed`
/// (`0x1b1a4d318` / `0x1b1a4d4dc`) walks through indirect nodes and, for an edge to an offset or sized indirect, compares only that range
/// (`compare_edge_values`, `0x1b1a65b44`). `indirect_attribute_set` (`0x1b1a55ad8`) and `indirect_attribute_reset` (`0x1b1a55cc0`) call
/// `mark_changed` with no type, so a redirection marks the readers whatever the values. A read never clears the bit; a complete run
/// clears it when it ends (`UpdateStack::update`, `0x1b1a4e51c`) and a cancelled run keeps it. So a running reader sees the change in the
/// same run (`changedValue` after reading again, or `anyInputsChanged` without reading again), and not again in its next run.
///
/// Scenarios as in the probe `lim`, families `w2` to `w5`: `B`, read by `R`, stores a value with `withoutUpdate` while `R` runs. Expected
/// lines were printed by the same operations on the native framework, in separate processes, Debug = Release (`st` is
/// `valueState & 0x0B`). The `field` kinds read `p.y` through `makeOffsetFieldAttribute`, the local offset indirect; native ran them with
/// `unsafeOffset(at: 8, as: Int.self)`, its offset indirect (a declared analogue: the local `unsafeOffset(at:as:)` is a projection rule).
@Suite struct ChangedWhileRunningTests {
    static let native: [String] = [
        "w2|sameRunNoCancel|R1 R2 R:chA=true R:wc=false p1:stR=8,stA=8 R3 R:chA=false p2:stR=8 runs=R3",
        "w2|nextRunNoCancel|R1 R2 R:wc=false p1:stR=8,stA=8 R3 R:chA=false p2:stR=8 runs=R3",
        "w2|cancelInA|R1 R2 R:wc=true p1:stR=9,stA=9 R3 R:chA=true p2:stR=8 runs=R3",
        "w2|cancelInR|R1 R2 R:wc=true p1:stR=9,stA=8 R3 R:chA=true p2:stR=8 runs=R3",
        "w2|oneReadCancelInA|R1 R2 R:wc=true p1:stR=9,stA=9 R3 R:chA=true p2:stR=8 runs=R3",
        "w2|sameValueCancelInA|R1 R2 R:wc=true p1:stR=9,stA=9 R3 R:chA=false p2:stR=8 runs=R3",
        "w2|noReread|R1 R2 R:wc=true p1:stR=9,stA=9 R3 R:chA=true p2:stR=8 runs=R3",
        "w3|otherReaderSameRun|R1 R2 R:any=true p1:stR=8 R3 R:any=false R:ch=false p2:stR=8 runs=R3",
        "w3|otherReaderCancel|R1 R2 p1:stR=9 R3 R:any=true R:ch=true p2:stR=8 runs=R3",
        "w3|inputSameRunReread|R1 R2 R:ch=true p1:stR=8 R3 R:any=false R:ch=false p2:stR=8 runs=R3",
        "w3|inputSameRunAny|R1 R2 R:any=true p1:stR=8 R3 R:any=false R:ch=false p2:stR=8 runs=R3",
        "w3|inputCancel|R1 R2 p1:stR=9 R3 R:any=true R:ch=true p2:stR=8 runs=R3",
        "w4|sameValue.Reread|R1 R2 R:v=0,ch=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|sameValue.Any|R1 R2 R:any=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|sameValue.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R4",
        "w4|direct.Reread|R1 R2 R:v=7,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|direct.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|direct.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=7,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|offIn.Reread|R1 R2 R:v=7,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|offIn.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|offIn.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=7,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|offOut.Reread|R1 R2 R:v=0,ch=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|offOut.Any|R1 R2 R:any=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|offOut.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R4",
        "w4|off0In.Reread|R1 R2 R:v=7,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|off0In.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|off0In.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=7,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|off0Out.Reread|R1 R2 R:v=0,ch=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|off0Out.Any|R1 R2 R:any=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|off0Out.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R4",
        "w4|indSrc.Reread|R1 R2 R:v=7,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indSrc.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indSrc.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=7,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|indRedirect.Reread|R1 R2 R:v=5,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=5,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indRedirect.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=5,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indRedirect.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=5,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|indRedirectSame.Reread|R1 R2 R:v=0,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indRedirectSame.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|indRedirectSame.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=0,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|invalidate.Reread|R1 R2 R:v=0,ch=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|invalidate.Any|R1 R2 R:any=false p1:stR=9 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|invalidate.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R4",
        "w4|fieldIn.Reread|R1 R2 R:v=7,ch=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|fieldIn.Any|R1 R2 R:any=true p1:stR=8 p1b:stR=8 R3 R:any=false R:v=7,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|fieldIn.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=true R:v=7,ch=true p2:stR=8 p3:stR=8 runs=R4",
        "w4|fieldOut.Reread|R1 R2 R:v=0,ch=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|fieldOut.Any|R1 R2 R:any=false p1:stR=8 p1b:stR=8 R3 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R3",
        "w4|fieldOut.Cancel|R1 R2 p1:stR=9 R3 p1b:stR=9 R4 R:any=false R:v=0,ch=false p2:stR=8 p3:stR=8 runs=R4",
        "w5|nested|R1 S1 S2 S:v=7,ch=true R2 R:v=7,ch=true,wc=false p1:stR=8,stS=8 S3 S:any=false R3 R:any=false p2:stR=8,stS=8 runs=R3,S3",
        "w5|nestedCancel|R1 S1 S2 S:v=7,ch=true p1:stR=9,stS=9 S3 S:any=true R2 R:any=true p2:stR=8,stS=8 runs=R2,S3",
        "w5|nestedOuter|R1 S1 S2 R2 R:v=7,ch=true,wc=false p1:stR=8,stS=8 S3 R3 R:any=false p2:stR=8,stS=8 runs=R3,S3",
        "w5|normalReread|R:v=7 p1:val=200,stR=8 p1b:val=200,stR=8 p2:val=307,stR=8 runs=R3",
        "w5|normalNoReread|p1:val=200,stR=8 p1b:val=200,stR=8 p2:val=307,stR=8 runs=R3",
        "w5|normalCancel|R:v=7 p1:val=200,stR=9 p1b:val=307,stR=8 p2:val=407,stR=8 runs=R4",
    ]

    /// Cases where the local engine still differs from native for reasons other than D-L3:
    /// - `offIn.Any`, `off0In.Any`: the local typed `unsafeOffset(at:as:)` is a projection rule, not an offset indirect, so a change of the
    ///   pair reaches `R` only when the projection runs again (in `R`'s next run), not as it is stored.
    /// - `invalidate.Any`: native leaves `R` dirty (`stR=9`) after `invalidateValue` of an input of `R` during `R`'s run (dirty propagation,
    ///   not the changed bit: native `value_mark` calls `mark_changed` only for some attribute types, and `changed` matches here).
    static let otherDifferences: Set<String> = ["w4|offIn.Any", "w4|off0In.Any", "w4|invalidate.Any"]

    struct Pair { var x: Int; var y: Int }

    private final class Log {
        var lines: [String] = []
        func emit(_ name: String) -> String { defer { lines = [] }; return "\(name)|\(lines.joined(separator: " "))" }
    }

    @MainActor static func st(_ a: Attribute<Int>) -> UInt8 { a.valueState.rawValue & 0x0B }

    /// `w2`: `A` (a rule over `a`) is stored again while `R` runs (`B` writes `a` and `R` reads `A` again, or `A`'s update is cancelled).
    @MainActor static func waitedVariant(_ v: String) -> String {
        let g = Graph(), log = Log()
        var phase = 0, rRuns = 0
        let a = g.makeInput(0), b = g.makeInput(0), tick = g.makeInput(0)
        let A = g.makeRule { () -> Int in
            if phase == 1 && (v == "cancelInA" || v == "oneReadCancelInA" || v == "sameValueCancelInA") { g.cancelUpdate() }
            return v == "sameValueCancelInA" ? g.value(of: a) / 10 : g.value(of: a)
        }
        let B = g.makeRule { () -> Int in if phase == 1 { g.withoutUpdate { g.setValue(7, for: a) } }; return g.value(of: b) }
        let r = g.makeStatefulRule { (c: inout RuleContext<Int>) in
            rRuns += 1; log.lines.append("R\(rRuns)"); _ = g.value(of: tick)
            if phase == 0 { _ = g.value(of: A) }
            if phase == 1 {
                if v != "oneReadCancelInA" { _ = g.value(of: A) }
                _ = g.value(of: B)
                if v != "noReread" { _ = g.value(of: A) }
                if v == "sameRunNoCancel" { log.lines.append("R:chA=\(c.changedValue(of: A).changed)") }
                if v == "cancelInR" || v == "noReread" { g.cancelUpdate() }
                log.lines.append("R:wc=\(g.updateWasCancelled)")
            }
            if phase == 2 { log.lines.append("R:chA=\(c.changedValue(of: A).changed)") }
            c.value = rRuns
        }
        _ = g.value(of: r)
        phase = 1; g.setValue(1, for: tick); _ = g.value(of: r); log.lines.append("p1:stR=\(st(r)),stA=\(st(A))")
        phase = 2
        if v == "nextRunNoCancel" || v == "sameRunNoCancel" { g.setValue(2, for: tick) }
        _ = g.value(of: r); log.lines.append("p2:stR=\(st(r))")
        log.lines.append("runs=R\(rRuns)")
        return log.emit("w2|\(v)")
    }

    /// `w3`: a source stored while `R` runs and not read by `R` afterwards (another reader updates it, or it is an input `B` writes).
    @MainActor static func storedWhileRunning(_ v: String) -> String {
        let g = Graph(), log = Log()
        var phase = 0, rRuns = 0
        let a = g.makeInput(0), b = g.makeInput(0), tick = g.makeInput(0)
        let A = g.makeRule { g.value(of: a) }
        let usesA = v.hasPrefix("other")
        let B = g.makeRule { () -> Int in
            if phase == 1 { g.withoutUpdate { g.setValue(7, for: a) }; if usesA { _ = g.value(of: A) } }
            return g.value(of: b)
        }
        let src = usesA ? A : a
        let r = g.makeStatefulRule { (c: inout RuleContext<Int>) in
            rRuns += 1; log.lines.append("R\(rRuns)"); _ = g.value(of: tick)
            if phase == 0 { _ = g.value(of: src) }
            if phase == 1 {
                _ = g.value(of: src); _ = g.value(of: B)
                if v == "inputSameRunReread" { _ = g.value(of: src); log.lines.append("R:ch=\(c.changedValue(of: src).changed)") }
                if v == "otherReaderSameRun" || v == "inputSameRunAny" {
                    log.lines.append("R:any=\(g.anyInputsChanged(excluding: [tick.identifier, B.identifier]))")
                }
                if v == "otherReaderCancel" || v == "inputCancel" { g.cancelUpdate() }
            }
            if phase == 2 {
                log.lines.append("R:any=\(g.anyInputsChanged(excluding: [tick.identifier, B.identifier]))")
                log.lines.append("R:ch=\(c.changedValue(of: src).changed)")
            }
            c.value = rRuns
        }
        _ = g.value(of: r)
        phase = 1; g.setValue(1, for: tick); _ = g.value(of: r); log.lines.append("p1:stR=\(st(r))")
        phase = 2
        if !v.hasSuffix("Cancel") { g.setValue(2, for: tick) }
        _ = g.value(of: r); log.lines.append("p2:stR=\(st(r))")
        log.lines.append("runs=R\(rRuns)")
        return log.emit("w3|\(v)")
    }

    /// `w4`: what `B` changes (`kind`) and how `R` looks at it (`mode`: `Reread` reads the source again and asks `changedValue`, `Any`
    /// asks `anyInputsChanged` without reading again, `Cancel` cancels and the retry asks). Without `Cancel` the next run asks too.
    @MainActor static func changedWhileRunning(_ kind: String, _ mode: String) -> String {
        let g = Graph(), log = Log()
        var phase = 0, rRuns = 0
        let a = g.makeInput(0), a2 = g.makeInput(kind == "indRedirectSame" ? 0 : 5), b = g.makeInput(0), tick = g.makeInput(0)
        let p = g.makeInput(Pair(x: 0, y: 0))
        let indirect = IndirectAttribute(source: a)
        let ruleA = g.makeRule { g.value(of: a) }
        let src: Attribute<Int>
        switch kind {
        case "offIn", "offOut": src = p.unsafeOffset(at: 8, as: Int.self)
        case "off0In", "off0Out": src = p.unsafeOffset(at: 0, as: Int.self)
        case "fieldIn", "fieldOut": src = g.makeOffsetFieldAttribute(of: p, keyPath: \Pair.y)
        case "indSrc", "indRedirect", "indRedirectSame": src = Attribute<Int>(identifier: indirect.identifier)
        case "invalidate": src = ruleA
        default: src = a
        }
        let B = g.makeRule { () -> Int in
            if phase == 1 {
                g.withoutUpdate {
                    switch kind {
                    case "sameValue": g.setValue(0, for: a)
                    case "offIn", "off0Out", "fieldIn": g.setValue(Pair(x: 0, y: 7), for: p)
                    case "offOut", "off0In", "fieldOut": g.setValue(Pair(x: 7, y: 0), for: p)
                    case "indRedirect", "indRedirectSame": var i = indirect; i.source = a2
                    case "invalidate": g.invalidateValue(of: ruleA)
                    default: g.setValue(7, for: a)
                    }
                }
            }
            return g.value(of: b)
        }
        let r = g.makeStatefulRule { (c: inout RuleContext<Int>) in
            rRuns += 1; log.lines.append("R\(rRuns)"); _ = g.value(of: tick)
            if phase == 0 { _ = g.value(of: src) }
            if phase == 1 {
                _ = g.value(of: src); _ = g.value(of: B)
                if mode == "Reread" { log.lines.append("R:v=\(g.value(of: src)),ch=\(c.changedValue(of: src).changed)") }
                if mode == "Any" { log.lines.append("R:any=\(g.anyInputsChanged(excluding: [tick.identifier, B.identifier]))") }
                if mode == "Cancel" { g.cancelUpdate() }
            }
            if phase == 2 {
                log.lines.append("R:any=\(g.anyInputsChanged(excluding: [tick.identifier, B.identifier]))")
                log.lines.append("R:v=\(g.value(of: src)),ch=\(c.changedValue(of: src).changed)")
            }
            c.value = rRuns
        }
        _ = g.value(of: r)
        phase = 1; g.setValue(1, for: tick); _ = g.value(of: r); log.lines.append("p1:stR=\(st(r))")
        _ = g.value(of: r); log.lines.append("p1b:stR=\(st(r))")
        phase = 2
        if mode != "Cancel" { g.setValue(2, for: tick) }
        _ = g.value(of: r); log.lines.append("p2:stR=\(st(r))")
        phase = 3; _ = g.value(of: r); log.lines.append("p3:stR=\(st(r))")
        log.lines.append("runs=R\(rRuns)")
        return log.emit("w4|\(kind).\(mode)")
    }

    /// `w5`: nested readers (`S`, stateful, runs inside `R`'s run, or before it as a dirty input) and plain rules.
    @MainActor static func nestedAndPlain(_ v: String) -> String {
        let g = Graph(), log = Log()
        var phase = 0, rRuns = 0, sRuns = 0
        let a = g.makeInput(0), b = g.makeInput(0), tick = g.makeInput(0), u = g.makeInput(0)
        let B = g.makeRule { () -> Int in if phase == 1 { g.withoutUpdate { g.setValue(7, for: a) } }; return g.value(of: b) }
        if v.hasPrefix("normal") {
            let r = g.makeRule { () -> Int in
                rRuns += 1; _ = g.value(of: tick); let x = g.value(of: a)
                if phase == 1 {
                    _ = g.value(of: B)
                    if v != "normalNoReread" { log.lines.append("R:v=\(g.value(of: a))") }
                    if v == "normalCancel" { g.cancelUpdate() }
                }
                return rRuns * 100 + x
            }
            _ = g.value(of: r)
            phase = 1; g.setValue(1, for: tick); log.lines.append("p1:val=\(g.value(of: r)),stR=\(st(r))")
            phase = 2; log.lines.append("p1b:val=\(g.value(of: r)),stR=\(st(r))")
            g.setValue(2, for: tick); log.lines.append("p2:val=\(g.value(of: r)),stR=\(st(r))")
            log.lines.append("runs=R\(rRuns)")
            return log.emit("w5|\(v)")
        }
        let s = g.makeStatefulRule { (c: inout RuleContext<Int>) in
            sRuns += 1; log.lines.append("S\(sRuns)"); _ = g.value(of: u)
            if v != "nestedOuter" { _ = g.value(of: a) }
            if phase == 1 {
                _ = g.value(of: B)
                if v != "nestedOuter" { log.lines.append("S:v=\(g.value(of: a)),ch=\(c.changedValue(of: a).changed)") }
                if v == "nestedCancel" { g.cancelUpdate() }
            }
            if phase == 2 && v != "nestedOuter" { log.lines.append("S:any=\(g.anyInputsChanged(excluding: [u.identifier, B.identifier]))") }
            c.value = sRuns
        }
        let r = g.makeStatefulRule { (c: inout RuleContext<Int>) in
            rRuns += 1; log.lines.append("R\(rRuns)"); _ = g.value(of: tick); _ = g.value(of: a)
            _ = g.value(of: s)
            if phase == 1 {
                log.lines.append("R:v=\(g.value(of: a)),ch=\(c.changedValue(of: a).changed),wc=\(g.updateWasCancelled)")
            }
            if phase == 2 { log.lines.append("R:any=\(g.anyInputsChanged(excluding: [tick.identifier, s.identifier]))") }
            c.value = rRuns
        }
        _ = g.value(of: r)
        phase = 1; g.setValue(1, for: tick); g.setValue(1, for: u); _ = g.value(of: r)
        log.lines.append("p1:stR=\(st(r)),stS=\(st(s))")
        phase = 2
        if v != "nestedCancel" { g.setValue(2, for: tick); g.setValue(2, for: u) }
        _ = g.value(of: r); log.lines.append("p2:stR=\(st(r)),stS=\(st(s))")
        log.lines.append("runs=R\(rRuns),S\(sRuns)")
        return log.emit("w5|\(v)")
    }

    @MainActor static func run(_ key: String) -> String {
        let parts = key.split(separator: "|").map(String.init)
        switch parts[0] {
        case "w2": return waitedVariant(parts[1])
        case "w3": return storedWhileRunning(parts[1])
        case "w4":
            let kindAndMode = parts[1].split(separator: ".").map(String.init)
            return changedWhileRunning(kindAndMode[0], kindAndMode[1])
        default: return nestedAndPlain(parts[1])
        }
    }

    @MainActor @Test(arguments: 0..<native.count)
    func matchesNative(_ i: Int) {
        let expected = Self.native[i]
        let key = expected.split(separator: "|").prefix(2).joined(separator: "|")
        let local = Self.run(key)
        if Self.otherDifferences.contains(key) {
            withKnownIssue("differs from native for a reason other than D-L3 (see otherDifferences)") {
                #expect(local == expected)
            }
        } else {
            #expect(local == expected)
        }
    }
}
