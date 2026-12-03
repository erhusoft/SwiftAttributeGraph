import Testing
@testable import SwiftAttributeGraph

/// Characterization of the input edges of a ``ResumableRule`` against a stateful closure rule that performs the same reads in
/// the same order. There is no native counterpart: the contract is internal. A resumable rule must end every evaluation with the
/// same edges, the same `hasChanged` answers, the same dirty state and the same number of evaluations as the closure rule, except
/// for the cancelled read itself, where by design it keeps its confirmed value and stays dirty and pending (see
/// `CooperativeCancellationTests`). An input the rule waits on becomes an edge when the rule resumes, or when the evaluation is
/// cancelled while waiting (γ), where a closure rule records it as it reads it.
///
/// A resumable rule suspends only on a dirty input it did not read in its previous evaluation: an existing edge to a dirty input
/// is brought up to date by the update stack before the first step. Scenarios prefixed `prefetched` exercise that path.
///
/// Three parts of the contract were inconsistencies found on 2026-12-03 and fixed with these tests:
/// - The first step starts the edges as `NodeTable.beginRun` does, so an edge recorded by an external read before the evaluation
///   starts, and an edge read in a cancelled evaluation, is kept for that evaluation like for a closure rule.
/// - A cancelled resumable evaluation moves back the version its changed edges saw and keeps its read edges for the retry, as the
///   cancelled path of `run(_:)` does, so the retry sees the inputs that changed. A cancel while the rule is suspended leaves it
///   dirty and pending too, so the next read runs the rule instead of keeping the old value.
/// - γ: an evaluation cancelled while waiting on an input it never read before records that input as an edge when its frame is
///   removed, so the retry brings it up to date before the first step and sees it as changed (`cancelledWhileWaiting`; the effect
///   on the resumable rule alone is stated in `cancelWhileWaitingRecordsTheWaitedInput`).
@Suite struct ResumableEdgeLifecycleTests {
    enum Op { case read(String), changed(String), cancel }
    enum Drive { case phase(Int), set(String, Int), get, snap(String), external(String), suspensions(String), destroyB, invalidateB }

    final class Env {
        var phase = 0, runs = 0, suspensions = 0
        var log: [String] = []
        var script: [Int: [Op]] = [:]
        var hook: [Int: (Env) -> Void] = [:]
        var hookA: [Int: (Env) -> Void] = [:]
        var attrs: [String: Attribute<Int>] = [:]
        weak var graph: Graph!
        var reader: Attribute<Int>!
        var ops: [Op] { script[phase] ?? [.read("tick")] }
    }

    struct Scripted: ResumableRule {
        let env: Env
        var pc = 0
        static var initialValue: Int? { 0 }
        mutating func resume(_ context: inout ResumableRuleContext<Int>) -> RuleStep {
            if context.isFirstStep { pc = 0; env.runs += 1; env.log.append("R\(env.runs)") }
            let ops = env.ops
            while pc < ops.count {
                switch ops[pc] {
                case .read(let n):
                    if case .pending = context.poll(env.attrs[n]!) { env.suspensions += 1; return .needsInput(env.attrs[n]!.erased) }
                case .changed(let n): env.log.append("\(n)?=\(context.hasChanged(env.attrs[n]!))")
                case .cancel: env.graph.cancelUpdate(); env.log.append("wc=\(env.graph.updateWasCancelled)")
                }
                pc += 1
            }
            context.value = env.runs
            return .finished
        }
    }

    struct Scenario {
        let name: String
        let script: [Int: [Op]]
        var hook: [Int: (Env) -> Void] = [:]
        /// Runs inside `A`'s rule, by phase.
        var hookA: [Int: (Env) -> Void] = [:]
        /// Creates `B` in a subgraph of its own, which `destroyB` invalidates.
        var bInSubgraph = false
        let drive: [Drive]
    }

    /// `A`, `B`, `C` are closure rules of the inputs `a`, `b`, `c`; `B` runs `hook[phase]`. `R` reads `tick` first in every
    /// evaluation. `snap` logs `R`'s dirty (`d`), pending (`p`) and value (`v`) bits and its edges.
    @MainActor static func run(_ s: Scenario, resumable: Bool) -> String {
        let graph = Graph()
        let env = Env()
        env.graph = graph; env.script = s.script; env.hook = s.hook; env.hookA = s.hookA
        let a = graph.makeInput(0), b = graph.makeInput(0), c = graph.makeInput(0), tick = graph.makeInput(0)
        let A = graph.makeRule { () -> Int in env.hookA[env.phase]?(env); return graph.value(of: a) }
        let bSubgraph = s.bInSubgraph ? graph.makeSubgraph() : nil
        func makeB() -> Attribute<Int> { graph.makeRule { () -> Int in env.hook[env.phase]?(env); return graph.value(of: b) } }
        let B = bSubgraph.map { sub in graph.withCurrent(sub) { makeB() } } ?? makeB()
        let C = graph.makeRule { graph.value(of: c) }
        env.attrs = ["a": a, "b": b, "c": c, "tick": tick, "A": A, "B": B, "C": C]
        let names = [a.id.index: "a", b.id.index: "b", c.id.index: "c", tick.id.index: "tick", A.id.index: "A", B.id.index: "B", C.id.index: "C"]
        let r = resumable ? graph.makeResumableRule(Scripted(env: env)) : graph.makeStatefulRule { (ctx: inout RuleContext<Int>) in
            env.runs += 1; env.log.append("R\(env.runs)")
            for op in env.ops {
                switch op {
                case .read(let n): _ = graph.value(of: env.attrs[n]!)
                case .changed(let n): env.log.append("\(n)?=\(graph.inputChanged(of: ctx.attribute.id.index, attribute: env.attrs[n]!))")
                case .cancel: graph.cancelUpdate(); env.log.append("wc=\(graph.updateWasCancelled)")
                }
            }
            ctx.value = env.runs
        }
        env.reader = r
        for d in s.drive {
            switch d {
            case .phase(let p): env.phase = p
            case .set(let n, let v): graph.setValue(v, for: env.attrs[n]!)
            case .get: env.log.append("=\(graph.value(of: r))")
            case .external(let n): env.log.append("ext=\(AnyRuleContext(attribute: r.identifier)[env.attrs[n]!])")
            case .destroyB: bSubgraph!.invalidate(); env.log.append("B:dead=\(!graph.contains(B.id))")
            case .invalidateB: graph.invalidateValue(of: B)
            case .suspensions(let label): env.log.append("\(label):s=\(env.suspensions)"); env.suspensions = 0
            case .snap(let label):
                let n = Int(r.id.index), st = graph.table.state[n]
                let bits = (st & NodeState.dirty != 0 ? "d" : "") + (st & NodeState.pending != 0 ? "p" : "") + (st & NodeState.hasValue != 0 ? "v" : "")
                env.log.append("\(label):\(bits)[\(graph.table.inputs[n].map { names[$0.source] ?? "?" }.joined(separator: ","))]")
            }
        }
        env.log.append("runs=\(env.runs)")
        return env.log.joined(separator: " ")
    }

    /// Runs without reading anything but `tick`, then changes every source: an edge that survived is pruned by the next evaluation.
    static let tail: [Drive] = [
        .phase(9), .set("tick", 9), .get, .snap("t9"),
        .set("a", 90), .snap("a90"), .get, .set("b", 90), .snap("b90"), .get, .set("c", 90), .snap("c90"), .get,
        .set("tick", 10), .get, .set("a", 91), .snap("a91"), .set("b", 91), .snap("b91"), .set("c", 91), .snap("c91"),
    ]
    static let first: [Drive] = [.get, .phase(1)]
    @MainActor static func inSuspension(_ body: @escaping (Env) -> Void) -> [Int: (Env) -> Void] { [1: body] }
    @MainActor static let writeA: (Env) -> Void = { e in e.graph.withoutUpdate { e.graph.setValue(7, for: e.attrs["a"]!) } }
    @MainActor static let readCForR: (Env) -> Void = { e in e.log.append("ext=\(AnyRuleContext(attribute: e.reader.identifier)[e.attrs["C"]!])") }
    @MainActor static let cancel: (Env) -> Void = { e in e.graph.cancelUpdate() }

    @MainActor static let equivalent: [Scenario] = [
        Scenario(name: "readThenSuspendReread", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "readThenSuspendNoReread", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B"), .changed("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "sourceChangesWhileSuspended", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B"), .changed("A")],
                                                               2: [.read("tick"), .changed("A"), .read("A")]],
                 hook: inSuspension(writeA), drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "sourceChangesWhileSuspendedReread", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B"), .changed("A"), .read("A")],
                                                                     2: [.read("tick"), .changed("A"), .read("A")]],
                 hook: inSuspension(writeA), drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "externalNewEdgeWhileSuspended", script: [0: [.read("tick")], 1: [.read("tick"), .read("B"), .changed("C")]],
                 hook: inSuspension(readCForR), drive: first + [.set("tick", 1), .get, .snap("p1"), .set("c", 1), .snap("c1"), .get, .snap("c1g")] + tail),
        Scenario(name: "externalExistingEdgeWhileSuspended", script: [0: [.read("tick"), .read("C")], 1: [.read("tick"), .read("B"), .changed("C")]],
                 hook: inSuspension(readCForR), drive: first + [.set("tick", 1), .get, .snap("p1"), .set("c", 1), .snap("c1"), .get, .snap("c1g")] + tail),
        Scenario(name: "twoSuspensions", script: [0: [.read("tick"), .read("A")],
                                                  1: [.read("tick"), .read("A"), .read("B"), .read("C"), .changed("A"), .changed("B"), .changed("C")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "twoSuspensionsTwoEvaluations", script: [0: [.read("tick")], 1: [.read("tick"), .read("B"), .read("C")],
                                                                2: [.read("tick"), .read("B"), .read("C"), .changed("B"), .changed("C")]],
                 drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .set("b", 2), .set("c", 2), .set("tick", 2), .get, .snap("p2")] + tail),
        Scenario(name: "prefetchedReread", script: [0: [.read("tick"), .read("A"), .read("B")], 1: [.read("tick"), .read("A"), .read("B"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .snap("a1"), .get, .snap("p1"), .set("b", 1), .set("tick", 1), .get, .snap("p1b")] + tail),
        Scenario(name: "prefetchedDropOne", script: [0: [.read("tick"), .read("A"), .read("B"), .read("C")], 1: [.read("tick"), .read("B"), .read("C")]],
                 drive: first + [.set("b", 1), .set("c", 1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "prefetchedCancelInInput", script: [0: [.read("tick"), .read("A"), .read("B")], 1: [.read("tick"), .read("A"), .read("B")],
                                                           2: [.read("tick"), .changed("A"), .changed("B"), .read("A"), .read("B")]],
                 hook: inSuspension(cancel), drive: first + [.set("a", 1), .get, .set("b", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
    ]

    /// Cancelled evaluations: equal after the cancelled read (its returned value and the state and edges right after it differ by design).
    @MainActor static let cancelled: [Scenario] = [
        Scenario(name: "cancelBeforeReadNothingChanged", script: [0: [.read("tick"), .read("A")], 1: [.cancel, .read("tick"), .read("A")],
                                                                  2: [.read("tick"), .changed("A"), .read("A")]],
                 drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
    ]

    @MainActor static let cancelledWithChanges: [Scenario] = [
        Scenario(name: "cancelBeforeRead", script: [0: [.read("tick"), .read("A")], 1: [.cancel, .read("tick"), .read("A")], 2: [.read("tick"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelAfterRead", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .cancel], 2: [.read("tick"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelAfterNewRead", script: [0: [.read("tick")], 1: [.read("tick"), .read("A"), .cancel], 2: [.read("tick")]],
                 drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelWhileSuspended", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                        2: [.read("tick"), .changed("tick"), .changed("A"), .read("A"), .read("B")]],
                 hook: inSuspension(cancel), drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelAfterSuspension", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("B"), .read("A"), .cancel],
                                                         2: [.read("tick"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "doubleCancel", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .cancel],
                                                2: [.read("tick"), .changed("tick"), .changed("A"), .read("A")]],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelFirstEvaluation", script: [0: [.read("tick"), .read("A"), .cancel], 2: [.read("tick"), .changed("A"), .read("A")]],
                 drive: [.get, .snap("p1"), .phase(2), .set("a", 1), .get, .snap("p2")] + tail),
    ]

    /// Cancelled while waiting on an input that is not an edge yet (γ).
    @MainActor static let cancelledWhileWaiting: [Scenario] = [
        Scenario(name: "doubleCancelWhileSuspended", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                              2: [.read("tick"), .changed("tick"), .changed("A"), .read("A"), .read("B")]],
                 hook: inSuspension(cancel),
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "cancelFirstEvaluationWhileSuspended", script: [0: [.read("tick"), .read("A"), .read("B")],
                                                                       2: [.read("tick"), .changed("A"), .changed("B"), .read("A"), .read("B")]],
                 hook: [0: cancel], drive: [.get, .snap("p1"), .phase(2), .set("a", 1), .get, .snap("p2")] + tail),
    ]

    @MainActor static let externalBeforeFirstStep: [Scenario] = [
        Scenario(name: "externalNewEdgeIdle", script: [0: [.read("tick")], 1: [.read("tick"), .changed("C")]],
                 drive: [.get, .external("C"), .snap("x"), .phase(1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "externalExistingEdgeIdle", script: [0: [.read("tick"), .read("C")], 1: [.read("tick"), .changed("C")]],
                 drive: [.get, .external("C"), .snap("x"), .phase(1), .set("tick", 1), .get, .snap("p1")] + tail),
        Scenario(name: "externalEdgeDuringPrefetch", script: [0: [.read("tick"), .read("B")], 1: [.read("tick"), .read("B"), .changed("C")]],
                 hook: inSuspension(readCForR), drive: first + [.set("b", 1), .set("tick", 1), .get, .snap("p1"), .set("c", 1), .snap("c1"), .get, .snap("c1g")] + tail),
    ]

    /// Masks the read that was cancelled: the value it returned and the snapshot right after it. Snapshots taken between the cancel
    /// and the retry (`gone`, `inv`) keep the resumable rule's pending bit by design, so that bit is dropped there.
    static func afterCancelledRead(_ trace: String) -> String {
        trace.replacingOccurrences(of: #"=\d+ p1:\w*\[[^\]]*\]"#, with: "<cancelled>", options: .regularExpression)
            .replacingOccurrences(of: #"(gone|inv):dpv\["#, with: "$1:dv[", options: .regularExpression)
    }

    @MainActor @Test(arguments: 0..<11)
    func suspensionKeepsTheEdgesOfAClosureRule(_ i: Int) {
        let s = Self.equivalent[i]
        #expect(Self.run(s, resumable: true) == Self.run(s, resumable: false), "\(s.name)")
    }

    @MainActor @Test func cancelledEvaluationRetriesLikeAClosureRule() {
        for s in Self.cancelled {
            #expect(Self.afterCancelledRead(Self.run(s, resumable: true)) == Self.afterCancelledRead(Self.run(s, resumable: false)), "\(s.name)")
        }
    }

    /// The retry of a cancelled evaluation sees the inputs that changed and keeps the edges the cancelled evaluation read.
    @MainActor @Test(arguments: 0..<7)
    func cancelledEvaluationKeepsChangesAndReadEdges(_ i: Int) {
        let s = Self.cancelledWithChanges[i]
        #expect(Self.afterCancelledRead(Self.run(s, resumable: true)) == Self.afterCancelledRead(Self.run(s, resumable: false)), "\(s.name)")
    }

    /// γ: an evaluation cancelled while waiting on an input keeps that input as an edge, as a closure rule that read it does.
    /// `doubleCancelWhileSuspended`: the second read brings the input up to date (and cancels) before the first step, so the rule does
    /// not run once more. `cancelFirstEvaluationWhileSuspended`: the retry sees the waited input as changed.
    @MainActor @Test(arguments: 0..<2)
    func cancelledWhileWaitingKeepsTheWaitedInput(_ i: Int) {
        let s = Self.cancelledWhileWaiting[i]
        #expect(Self.afterCancelledRead(Self.run(s, resumable: true)) == Self.afterCancelledRead(Self.run(s, resumable: false)), "\(s.name)")
    }

    /// Edges of γ not covered by `cancelledWhileWaiting` (characterization, 2026-12-03):
    /// - `waitedExistingEdgeDirtied`: the input waited on is already an edge. `R` reads `A`, suspends on the new input `B`, whose rule
    ///   writes `a` (so `A`, an existing edge read earlier in the same evaluation, turns dirty while `R` waits); `R` then waits on `A`,
    ///   and `A`'s update cancels.
    /// - `waitedDestroyed`: `R` is cancelled while waiting on `B`, which lives in a subgraph of its own; the subgraph is invalidated
    ///   before the retry, which no longer reads `B`.
    /// - `waitedInvalidated`: the same, but `B` only has its value invalidated before the retry, which reads it again.
    @MainActor static let waitedEdges: [Scenario] = [
        Scenario(name: "waitedExistingEdgeDirtied", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B"), .read("A")],
                                                             2: [.read("tick"), .changed("A"), .changed("B"), .read("A"), .read("B")]],
                 hook: [1: writeA], hookA: [1: { e in e.graph.cancelUpdate() }],
                 drive: first + [.set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2")] + tail),
        Scenario(name: "waitedDestroyed", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                   2: [.read("tick"), .changed("A"), .read("A")], 9: [.read("tick")]],
                 hook: [1: cancel], bInSubgraph: true,
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .destroyB, .snap("gone"), .phase(2), .get, .snap("p2"),
                                 .phase(9), .set("tick", 9), .get, .snap("t9"), .set("a", 90), .snap("a90")]),
        Scenario(name: "waitedInvalidated", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                     2: [.read("tick"), .changed("A"), .changed("B"), .read("A"), .read("B")]],
                 hook: [1: cancel],
                 drive: first + [.set("a", 1), .set("tick", 1), .get, .snap("p1"), .invalidateB, .snap("inv"), .phase(2), .get, .snap("p2")] + tail),
    ]

    @MainActor @Test(arguments: 1..<3)
    func waitedInputEdgesMatchAClosureRule(_ i: Int) {
        let s = Self.waitedEdges[i]
        #expect(Self.afterCancelledRead(Self.run(s, resumable: true)) == Self.afterCancelledRead(Self.run(s, resumable: false)), "\(s.name)")
    }

    /// `waitedExistingEdgeDirtied`: the resumable rule and the closure rule agree on edges, states, evaluations and on `A` having
    /// changed for the retry. The same operations on native AttributeGraph (macOS 15.8.3, probe `lim` family `w`, closure rule only,
    /// Debug = Release) answer `changed == true`: the value `A`'s cancelled nested update stored marks the edge of the running rule
    /// (`mark_changed`), and the cancelled run keeps that mark (D-L3, `ChangedWhileRunningTests`).
    @MainActor @Test func waitedExistingEdgeDirtiedSeesTheChange() {
        let s = Self.waitedEdges[0]
        let resumable = Self.run(s, resumable: true), closure = Self.run(s, resumable: false)
        #expect(resumable.contains("R3 A?=true B?=true =3 p2:v[tick,A,B]"), "\(resumable)")
        #expect(closure.contains("R3 A?=true"), "\(closure)")
        #expect(resumable.replacingOccurrences(of: "=1 p1:dpv", with: "=2 p1:dv") == closure)
    }

    /// The semantic effect of γ on the resumable rule alone, stated apart from the comparison with the closure rule. Right after the
    /// cancel the waited input `B` is already an edge, so the rule observes it before resuming: the retry brings `B` up to date on the
    /// update stack before its first step and does not suspend on it (`s2:s=0`; before γ it suspended once more), and it sees `B` as
    /// changed. A retry that does not read `B` keeps the edge for that evaluation, and the next evaluation prunes it, as for any edge
    /// read in a cancelled evaluation.
    @MainActor @Test func cancelWhileWaitingRecordsTheWaitedInput() {
        let cancelInB: [Int: (Env) -> Void] = [1: Self.cancel]
        let reread = Scenario(name: "waitedReread", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                             2: [.read("tick"), .changed("B"), .read("A"), .read("B")]],
                              hook: cancelInB, drive: [.get, .suspensions("s0"), .phase(1), .set("a", 1), .set("tick", 1), .get, .snap("p1"),
                                                       .suspensions("s1"), .phase(2), .set("b", 5), .get, .snap("p2"), .suspensions("s2")])
        let trace = Self.run(reread, resumable: true)
        #expect(trace.contains("p1:dpv[tick,A,B] s1:s=1"), "\(trace)")
        #expect(trace.contains("B?=true"), "\(trace)")
        #expect(trace.contains("p2:v[tick,A,B] s2:s=0"), "\(trace)")

        let skip = Scenario(name: "waitedSkipped", script: [0: [.read("tick"), .read("A")], 1: [.read("tick"), .read("A"), .read("B")],
                                                            2: [.read("tick"), .read("A")], 9: [.read("tick")]],
                            hook: cancelInB, drive: [.get, .phase(1), .set("a", 1), .set("tick", 1), .get, .snap("p1"), .phase(2), .get, .snap("p2"),
                                                     .phase(9), .set("tick", 9), .get, .snap("t9"), .set("b", 9), .snap("b9")])
        let skipped = Self.run(skip, resumable: true)
        #expect(skipped.contains("p2:v[tick,A,B]"), "\(skipped)")
        #expect(skipped.contains("t9:v[tick] b9:v[tick]"), "\(skipped)")
        #expect(Self.afterCancelledRead(skipped) == Self.afterCancelledRead(Self.run(skip, resumable: false)))
    }

    /// An edge recorded by an external read before the first step is kept for this evaluation, as `NodeTable.beginRun` keeps it.
    @MainActor @Test(arguments: 0..<3)
    func firstStepKeepsEdgesKeptForThisEvaluation(_ i: Int) {
        let s = Self.externalBeforeFirstStep[i]
        #expect(Self.run(s, resumable: true) == Self.run(s, resumable: false), "\(s.name)")
    }

    /// The intentional part of the contract (oracle-free): the cancelled read returns the confirmed value and leaves the rule dirty
    /// and pending, where a closure rule stores the value it computed and is only dirty.
    @MainActor @Test func cancelledReadKeepsTheConfirmedValueAndStaysPending() {
        let s = Self.cancelled[0]
        #expect(Self.run(s, resumable: true).contains("wc=true =1 p1:dpv[tick,A]"))
        #expect(Self.run(s, resumable: false).contains("wc=true =2 p1:dv[tick,A]"))
    }

    /// A cancel while suspended, stated directly: the rule stays dirty and pending and the next read runs it with the changes of
    /// `tick` and `a`, instead of returning the old value.
    @MainActor @Test func cancelWhileSuspendedRunsAgainOnTheNextRead() {
        let trace = Self.run(Self.cancelledWithChanges[3], resumable: true)
        #expect(trace.contains("=1 p1:dpv["), "\(trace)")
        #expect(trace.contains("R3 tick?=true A?=true =3 p2:"), "\(trace)")
    }
}
