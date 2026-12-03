import Testing
@testable import SwiftAttributeGraph

/// A new edge `a -> R` created by an explicit-reader read while `R` is on the update stack prefetching its inputs, against
/// native AttributeGraph (macOS 15.8.3). Native `add_input` (`0x1b1a560d0`) gives the new edge the reader's dirty bit (`0x8`)
/// and, since the reader is on a stack (node bits `0xc0`), calls `reset_update` (`0x1b1a4f470`), which clears the input cursor
/// of every stack entry of that reader; the scan in `UpdateStack::update` (`0x1b1a4e51c`) then starts again from the first
/// edge, finds `0x8` and runs `R`'s body even though its only previous input did not change.
///
/// `R` reads only `S` (plus `x1`, `x2` in `low3`); `S` returns a constant. `S` turns dirty; while `R` prefetches it, `S` asks
/// `RuleContext(attribute: R).changedValue(of: a)`. `low`: `a` is older than `S` (inserted before the cursor); `high`: newer;
/// `low3`: older than three inputs, so the cursor is past the insertion point. Expected lines were printed by the same
/// operations on the native framework, separate processes, Debug = Release (probe `dn`, `p1`; `st` is `valueState & 0x0B`).
@Suite struct ExternalReadDuringPrefetchTests {
    static let native: [String] = [
        "p1|low|R1 S:stR=9:cv=(10,true) R2 afterRun:stR=8 a30:stR=9 R3 runs=R3/S2",
        "p1|high|R1 S:stR=9:cv=(10,true) R2 afterRun:stR=8 a30:stR=9 R3 runs=R3/S2",
        "p1|low3|R1 S:stR=9:cv=(10,true) R2 afterRun:stR=8 a30:stR=9 R3 runs=R3/S2",
    ]

    private final class State {
        var phase = 0, rRuns = 0, sRuns = 0
        var log: [String] = []
        var reader: Attribute<Int>?
    }

    @MainActor static func run(_ placement: String) -> String {
        let graph = Graph()
        let s = State()
        func st(_ x: Attribute<Int>) -> UInt8 { graph.valueState(of: x).rawValue & 0x0B }
        let aLow = graph.makeInput(10)
        let extra = placement == "low3" ? [graph.makeInput(1), graph.makeInput(2)] : []
        let u = graph.makeInput(0)
        var aHigh: Attribute<Int>?
        let a = { placement == "high" ? aHigh! : aLow }
        let nested = graph.makeRule { () -> Int in
            s.sRuns += 1; _ = graph.value(of: u)
            if s.phase == 1 {
                let r = RuleContext(attribute: s.reader!).changedValue(of: a())
                s.log.append("S:stR=\(st(s.reader!)):cv=(\(r.value),\(r.changed))")
            }
            return 0
        }
        let r = graph.makeRule { () -> Int in
            s.rRuns += 1; s.log.append("R\(s.rRuns)")
            return extra.reduce(0) { $0 + graph.value(of: $1) } + graph.value(of: nested)
        }
        aHigh = graph.makeInput(10)
        s.reader = r
        _ = graph.value(of: r)
        s.phase = 1; graph.setValue(1, for: u); _ = graph.value(of: r)
        s.log.append("afterRun:stR=\(st(r))")
        s.phase = 2
        graph.setValue(30, for: a()); s.log.append("a30:stR=\(st(r))"); _ = graph.value(of: r)
        s.log.append("runs=R\(s.rRuns)/S\(s.sRuns)")
        return "p1|\(placement)|" + s.log.joined(separator: " ")
    }

    @MainActor @Test(arguments: native)
    func newEdgeDuringPrefetchMakesTheReaderRun(_ expected: String) {
        #expect(Self.run(String(expected.split(separator: "|")[1])) == expected)
    }
}
