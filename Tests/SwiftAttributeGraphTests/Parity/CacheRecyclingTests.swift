import Testing
@testable import SwiftAttributeGraph

/// A new key of a rule type takes over the entry of that type that a cache pass aged, and native keeps the node of that entry:
/// `AG::Subgraph::cache_fetch` (15.8.3 `0x1b1a5d7b0`) removes its inputs (`Graph::remove_all_inputs`), marks it dirty and pending
/// (`state |= 3`) and puts the new body in it (`Node::update_self`). The node keeps its identifier, its value, its flags and the room of
/// its edge vectors, so the body of the new key sees the value of the old one and a handle to the old entry names the new one.
///
/// Measured natively on macOS 15.8.3 in Debug and Release, one process each (`recycle-state` and `recycle-control` of
/// `tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`). Every subgraph has an invalidation observer and stays alive.
@Suite struct CacheRecyclingTests {
    final class Log: @unchecked Sendable {
        let graph: Graph
        var lines: [String] = []
        var last: Attribute<Int>?
        init(graph: Graph) { self.graph = graph }
    }

    /// The log of the running test, out of the rule so that its body is the native probe's.
    @TaskLocal static var log: Log?

    /// A cached rule that records what its node holds each time it runs. The input comes first so that the body has the same size on
    /// both sides (an `Attribute` is 4 bytes natively and 8 here).
    struct StateRule: Rule, Hashable {
        var inp: Attribute<Int>
        var key: Int
        static func == (lhs: StateRule, rhs: StateRule) -> Bool { lhs.key == rhs.key && lhs.inp == rhs.inp }
        func hash(into hasher: inout Hasher) {
            hasher.combine(key)
            hasher.combine(inp)
        }
        var value: Int {
            let has = context.hasValue
            let old = has ? String(context.value) : "-"
            let log = CacheRecyclingTests.log!
            log.last = attribute
            log.lines.append("k=\(key) id=\(log.graph.nativeOffset(of: attribute.erased)) hasValue=\(has) old=\(old) flags=\(attribute.flags.rawValue)")
            return inp.value &+ key * 10
        }
    }

    final class Scene {
        let graph = Graph()
        lazy var log = Log(graph: graph)
        var tokens: [SubgraphObservationToken] = []

        func subgraph() -> Subgraph {
            let s = Subgraph(graph: graph)
            tokens.append(graph.observe(s, onInvalidate: {}))
            return s
        }
        func input(_ value: Int, in s: Subgraph) -> Attribute<Int> { s.apply { Attribute(value: value) } }
        func id(_ attribute: Attribute<Int>) -> UInt32 { graph.nativeOffset(of: attribute.erased) }
        func cached(_ key: Int, _ inp: Attribute<Int>, in s: Subgraph) -> Int {
            s.apply { StateRule(inp: inp, key: key).cachedValue(options: [], owner: nil) }
        }
        func cachedIfExists(_ key: Int, _ inp: Attribute<Int>, in s: Subgraph) -> Int? {
            s.apply { StateRule(inp: inp, key: key).cachedValueIfExists(options: [], owner: nil) }
        }
    }

    /// Runs the case: the entry of key 1 is made, its flags set, a cache pass runs (or not) and key 2 is asked for.
    private func run(pass runsPass: Bool) -> (x: Scene, first: Attribute<Int>, second: Attribute<Int>, next: Attribute<Int>, value2: Int, ifExists1: Int?) {
        let x = Scene()
        return Self.$log.withValue(x.log) { run(x, pass: runsPass) }
    }

    private func run(_ x: Scene, pass runsPass: Bool) -> (x: Scene, first: Attribute<Int>, second: Attribute<Int>, next: Attribute<Int>, value2: Int, ifExists1: Int?) {
        let s0 = x.subgraph()
        let inp = x.input(5, in: s0)
        let pass = x.subgraph()
        #expect(x.id(inp) == 560)
        #expect(x.cached(1, inp, in: s0) == 15)
        let first = x.log.last!
        first.flags = AttributeFlags(rawValue: 6)
        if runsPass { pass.invalidate() }
        let value2 = x.cached(2, inp, in: s0)
        let second = x.log.last!
        let ifExists1 = x.cachedIfExists(1, inp, in: s0)
        let next = x.input(9, in: s0)
        return (x, first, second, next, value2, ifExists1)
    }

    @Test func aNewKeyTakesOverTheNodeOfTheEntryAPassAgedWithItsValueAndFlags() {  // recycle-state
        let r = run(pass: true)
        #expect(r.x.log.lines == [
            "k=1 id=920 hasValue=false old=- flags=0",
            "k=2 id=920 hasValue=true old=15 flags=6",
        ])
        #expect(r.first == r.second)
        #expect(r.second.flags.rawValue == 6)
        #expect(r.value2 == 25)
        #expect(r.ifExists1 == nil)
        #expect(r.x.id(r.next) == 1048)
    }

    @Test func withoutAPassTheNewKeyGetsANodeOfItsOwn() {  // recycle-control
        let r = run(pass: false)
        #expect(r.x.log.lines == [
            "k=1 id=920 hasValue=false old=- flags=0",
            "k=2 id=1560 hasValue=false old=- flags=0",
        ])
        #expect(r.first != r.second)
        #expect(r.value2 == 25)
        #expect(r.ifExists1 == 15)
        #expect(r.x.id(r.next) == 1632)
    }
}
