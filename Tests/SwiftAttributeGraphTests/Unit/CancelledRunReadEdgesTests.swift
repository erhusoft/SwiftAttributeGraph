import Testing
@testable import SwiftAttributeGraph

/// D-L1: input edges read during a cancelled run, against native AttributeGraph (macOS 15.8.3). After the body, `UpdateStack::update`
/// (`0x1b1a4e51c`) clears the edge bits `0x8` (changed) and `0x10` (used) and calls `remove_input` (`0x1b1a563f4`) only for an entry
/// that ran and was not cancelled (`state & 0xc == 0`, loop `0x1b1a4e788`; or `state & 9 == 1`, loop `0x1b1a4e928`). A cancelled
/// entry keeps both bits and prunes nothing, and no path clears `0x10` when a run begins, so an edge used in a cancelled run survives
/// the next complete run and is pruned by the one after, if it is not read again. This holds for edges to inputs and to rules, for a
/// cancel from the rule itself or from a nested rule (`UpdateStack::cancel` `0x1b1a4ed88` marks the parent stacks too), and for a
/// deadline cancel.
///
/// `R` (stateful) reads `tick` in every run; run 2 is cancelled and runs 3+ read neither `a` nor `S` unless stated. Scenarios as in the
/// probe `lim` family `d`: `m1`/`m1ex` read `a` (new / existing edge) and cancel; `vS` reads `a` and a new rule `S` and cancels, `vSnested`
/// lets `S` cancel; the `U` variants change `u` (read by `S`) before `a`; `deadline` cancels through `withDeadline` and
/// `cancelUpdateIfNeeded`; the rest are controls. Expected lines were printed by the same operations on the native framework, in separate
/// processes, Debug = Release (`st` is `valueState & 0x0B`; the `deadline` line drops the native `cancelUpdateIfNeeded` result `true`,
/// which the local API does not return).
@Suite struct CancelledRunReadEdgesTests {
    static let native: [String] = [
        "m1|R1 R2 R:cv=(10,true) R:wc=true after1:stR=9,stS=3 R3 after2:stR=8 a30:stR=9 R4 u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
        "m1ex|R1 R2 R:cv=(10,false) R:wc=true after1:stR=9,stS=3 R3 after2:stR=8 a30:stR=9 R4 u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
        "vS|R1 R2 R:wc=true after1:stR=9,stS=8 R3 after2:stR=8 a30:stR=9 R4 u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S1",
        "vSU|R1 R2 R:wc=true after1:stR=9,stS=8 R3 after2:stR=8 u5:stR=9 a30:stR=9 R4 R5 a40:stR=8 u6:stR=8 runs=R5/S2",
        "vSnested|R1 R2 S:wc=true R:wc=true after1:stR=9,stS=9 R3 after2:stR=8 a30:stR=9 R4 u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S2",
        "vSnestedU|R1 R2 S:wc=true R:wc=true after1:stR=9,stS=9 R3 after2:stR=8 u5:stR=9 a30:stR=9 R4 R5 a40:stR=8 u6:stR=8 runs=R5/S3",
        "noRead|R1 R2 R:wc=true after1:stR=9,stS=3 R3 after2:stR=8 a30:stR=8 u5:stR=8 R4 a40:stR=8 u6:stR=8 runs=R4/S0",
        "noCancel|R1 R2 R:cv=(10,true) R:wc=false after1:stR=8,stS=3 after2:stR=8 a30:stR=9 R3 u5:stR=8 R4 a40:stR=8 u6:stR=8 runs=R4/S0",
        "noCancelU|R1 R2 R:cv=(10,true) R:wc=false after1:stR=8,stS=3 after2:stR=8 u5:stR=8 a30:stR=9 R3 R4 a40:stR=8 u6:stR=8 runs=R4/S0",
        "reread|R1 R2 R:cv=(10,true) R:wc=true after1:stR=9,stS=3 R3 R:cv=(10,true) after2:stR=8 a30:stR=9 R4 R:cv=(30,true) u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
        "chgBefore|R1 R2 R:cv=(20,true) R:wc=true after1:stR=9,stS=3 R3 R:cv=(20,true) after2:stR=8 a30:stR=9 R4 R:cv=(30,true) u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
        "chgAfter|R1 R2 R:cv=(10,true) R:wc=true after1:stR=9,stS=3 a20:stR=9 R3 R:cv=(20,true) after2:stR=8 a30:stR=9 R4 R:cv=(30,true) u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
        "deadline|R1 R2 R:wc=true after1:stR=9,stS=3 R3 after2:stR=8 a30:stR=9 R4 u5:stR=8 R5 a40:stR=8 u6:stR=8 runs=R5/S0",
    ]

    private final class State {
        var phase = 0, rRuns = 0, sRuns = 0
        var log: [String] = []
    }

    @MainActor static func run(_ name: String) -> String {
        let id = name.hasSuffix("U") ? String(name.dropLast()) : name
        let graph = Graph()
        let s = State()
        func st(_ x: Attribute<Int>) -> UInt8 { x.valueState.rawValue & 0x0B }
        func cv(_ c: RuleContext<Int>, _ x: Attribute<Int>) -> String { let r = c.changedValue(of: x); return "(\(r.value),\(r.changed))" }
        let a = graph.makeInput(10), tick = graph.makeInput(0), u = graph.makeInput(0)
        let readsA0 = id == "m1ex" || id == "noRead"
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1; _ = graph.value(of: u)
            if s.phase == 1 && id == "vSnested" { graph.cancelUpdate(); s.log.append("S:wc=\(graph.updateWasCancelled)") }
            return 0
        }
        let r = graph.makeStatefulRule { (c: inout RuleContext<Int>) in
            s.rRuns += 1; _ = graph.value(of: tick); s.log.append("R\(s.rRuns)")
            if s.phase == 0 && readsA0 { _ = graph.value(of: a) }
            if s.phase == 1 {
                switch id {
                case "noRead": graph.cancelUpdate()
                case "noCancel": s.log.append("R:cv=" + cv(c, a))
                case "vS": _ = graph.value(of: a); _ = graph.value(of: nested); graph.cancelUpdate()
                case "vSnested": _ = graph.value(of: a); _ = graph.value(of: nested)
                case "deadline":
                    _ = graph.value(of: a)
                    graph.withDeadline(ContinuousClock.now.advanced(by: .seconds(-1))) { graph.cancelUpdateIfNeeded() }
                default: s.log.append("R:cv=" + cv(c, a)); graph.cancelUpdate()
                }
                s.log.append("R:wc=\(graph.updateWasCancelled)")
            }
            if s.phase == 2 && (id == "reread" || id == "chgBefore" || id == "chgAfter") { s.log.append("R:cv=" + cv(c, a)) }
            c.value = s.rRuns
        }
        _ = graph.value(of: r)
        if id == "chgBefore" { graph.setValue(20, for: a) }
        s.phase = 1; graph.setValue(1, for: tick); _ = graph.value(of: r)
        s.log.append("after1:stR=\(st(r)),stS=\(st(nested))")
        if id == "chgAfter" { graph.setValue(20, for: a); s.log.append("a20:stR=\(st(r))") }
        s.phase = 2; _ = graph.value(of: r)
        s.log.append("after2:stR=\(st(r))")
        if name.hasSuffix("U") {
            graph.setValue(5, for: u); s.log.append("u5:stR=\(st(r))"); _ = graph.value(of: r)
            graph.setValue(30, for: a); s.log.append("a30:stR=\(st(r))"); _ = graph.value(of: r)
        } else {
            graph.setValue(30, for: a); s.log.append("a30:stR=\(st(r))"); _ = graph.value(of: r)
            graph.setValue(5, for: u); s.log.append("u5:stR=\(st(r))"); _ = graph.value(of: r)
        }
        s.phase = 3; graph.setValue(3, for: tick); _ = graph.value(of: r)
        graph.setValue(40, for: a); s.log.append("a40:stR=\(st(r))"); _ = graph.value(of: r)
        graph.setValue(6, for: u); s.log.append("u6:stR=\(st(r))"); _ = graph.value(of: r)
        s.log.append("runs=R\(s.rRuns)/S\(s.sRuns)")
        return "\(name)|" + s.log.joined(separator: " ")
    }

    @MainActor @Test(arguments: native)
    func edgesReadInACancelledRunMatchNative(_ expected: String) {
        let name = String(expected.split(separator: "|")[0])
        #expect(Self.run(name) == expected)
    }
}
