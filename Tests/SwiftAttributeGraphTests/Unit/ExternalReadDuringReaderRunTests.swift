import Testing
@testable import SwiftAttributeGraph

/// D-N1: a new edge `a -> R` created by an explicit-reader read (`RuleContext(attribute: R).changedValue(of: a)`) from a rule `S`
/// that `R`'s body reads, so `R`'s body is active in an upper frame. Native AttributeGraph (macOS 15.8.3) clears the edge bits
/// `0x8`/`0x10` when that same run of `R` ends (`UpdateStack::update` `0x1b1a4e51c`): the edge is kept for that run only, is
/// pruned by the next run of `R` that does not read it, and is not changed in the next run when `a` did not change.
/// Expected values were printed by the same operations on the native framework, in separate processes, Debug = Release
/// (probe `dn`, scenarios `n1 plain` and `n1 cv3`).
@Suite struct ExternalReadDuringReaderRunTests {
    private final class State {
        var phase = 0, rRuns = 0, sRuns = 0
        var log: [String] = []
        var reader: Attribute<Int>?
    }

    @MainActor private static func run(readsInThirdRun: Bool) -> [String] {
        let graph = Graph()
        let a = graph.makeInput(10), tick = graph.makeInput(0)
        let s = State()
        func cv(_ r: (value: Int, changed: Bool)) -> String { "(\(r.value),\(r.changed))" }
        func dirty(_ x: Attribute<Int>) -> Bool { graph.valueState(of: x).rawValue & 0x1 != 0 }
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1
            s.log.append("S:cv=" + cv(RuleContext(attribute: s.reader!).changedValue(of: a)))
            return 0
        }
        let r = graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
            s.rRuns += 1
            _ = graph.value(of: tick)
            s.log.append("R\(s.rRuns)")
            if s.phase == 1 { _ = graph.value(of: nested) }
            if s.phase == 2 && readsInThirdRun { s.log.append("R:cv=" + cv(ctx.changedValue(of: a))) }
            ctx.value = s.rRuns
        }
        s.reader = r
        _ = graph.value(of: r)
        s.phase = 1; graph.setValue(1, for: tick); _ = graph.value(of: r)
        s.phase = 2; graph.setValue(2, for: tick); _ = graph.value(of: r)
        graph.setValue(30, for: a); s.log.append("a30:dirty=\(dirty(r))"); _ = graph.value(of: r)
        s.phase = 3; graph.setValue(3, for: tick); _ = graph.value(of: r)
        graph.setValue(40, for: a); s.log.append("a40:dirty=\(dirty(r))"); _ = graph.value(of: r)
        s.log.append("runs=R\(s.rRuns)/S\(s.sRuns)")
        return s.log
    }

    /// The third run does not read `a`: native prunes the edge there, so writing `a` does not dirty `R` (4 runs, not 5).
    @MainActor @Test func edgeCreatedDuringTheReadersRunIsPrunedByItsNextRun() {
        #expect(Self.run(readsInThirdRun: false) == [
            "R1", "R2", "S:cv=(10,true)", "R3", "a30:dirty=false", "R4", "a40:dirty=false", "runs=R4/S1",
        ])
    }

    /// The third run reads `a`, which did not change: native reports `changed = false` and keeps the edge.
    @MainActor @Test func edgeCreatedDuringTheReadersRunIsNotChangedInItsNextRun() {
        #expect(Self.run(readsInThirdRun: true) == [
            "R1", "R2", "S:cv=(10,true)", "R3", "R:cv=(10,false)", "a30:dirty=true", "R4", "R:cv=(30,true)", "R5",
            "a40:dirty=false", "runs=R5/S1",
        ])
    }
}
