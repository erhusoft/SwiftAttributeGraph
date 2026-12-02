import Testing
@testable import SwiftAttributeGraph

/// A subgraph made through a shared graph handle (`Graph(shared:)`): native makes it, in the context of the handle (`ver39`, `4d:observed_source_write_shared`,
/// Gemini round on `fc39a9e`); the engine stopped with `the parent subgraph was invalidated` because the handle looked in an empty table.
@Suite struct SharedHandleSubgraphTests {
    @Test func aSubgraphMadeThroughASharedHandleWorksAndSeesTheSameAttributes() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = g1.makeSubgraph()
        let source = g1.withCurrent(s1) { Attribute(value: 5) }
        let s2 = g2.makeSubgraph()
        let reader = g2.withCurrent(s2) { g2.makeRule { g2.value(of: source) + 1 } }
        #expect(g2.value(of: reader) == 6)
        g1.setValue(7, for: source)
        #expect(g2.value(of: reader) == 8)
    }

    @Test func aSubgraphWithAParentMadeThroughASharedHandleBelongsToThatParent() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let parent = g2.makeSubgraph()
        let child = g2.makeSubgraph(parent: parent)
        let attribute = g2.withCurrent(child) { Attribute(value: 1) }
        #expect(g2.value(of: attribute) == 1)
        #expect(g2.isValid(child))
        parent.invalidate()
        #expect(!g2.isValid(child))
        #expect(!g2.isValid(parent))
    }

    @Test func sharedHandleReadsSubgraphContextAndAncestry() {
        let primary = Graph()
        let shared = Graph(shared: primary)
        let parent = shared.makeSubgraph()
        let child = shared.makeSubgraph(parent: parent)
        #expect(shared.context(of: parent) == primary.context(of: parent))
        #expect(shared.isAncestor(parent, of: child))
        #expect(!shared.isAncestor(child, of: parent))
    }

    @Test func invalidatingASharedHandleInvalidatesOnlyItsOwnSubgraphs() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let g3 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let s3 = Subgraph(graph: g3)
        var notices: [String] = []
        _ = s1.addObserver { notices.append("s1") }
        _ = s2.addObserver { notices.append("s2") }
        _ = s3.addObserver { notices.append("s3") }
        let i2 = s2.apply { Attribute(value: 10) }
        let r1 = s1.apply { g1.makeRule { i2.value + 1 } }
        let i3 = s3.apply { Attribute(value: 30) }
        #expect(r1.value == 11)

        g2.invalidate()

        withExtendedLifetime((g1, g2, g3, s1, s2, s3)) {
            #expect(notices == ["s2"])
            #expect(s1.isValid)
            #expect(!s2.isValid)
            #expect(s3.isValid)
            #expect(r1.value == 11)
            #expect(i3.value == 30)
        }
    }

    @Test func invalidatingThePrimaryHandleKeepsSharedHandlesAndTheirSubgraphsAlive() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        var notices: [String] = []
        _ = s1.addObserver { notices.append("s1") }
        _ = s2.addObserver { notices.append("s2") }
        let i1 = s1.apply { Attribute(value: 10) }
        let i2 = s2.apply { Attribute(value: 20) }
        let r2Cross = s2.apply { g2.makeRule { i1.value + 1 } }
        let r2Local = s2.apply { g2.makeRule { i2.value + 2 } }
        #expect(r2Cross.value == 11)
        #expect(r2Local.value == 22)

        g1.invalidate()

        withExtendedLifetime((g1, g2, s1, s2)) {
            #expect(notices == ["s1"])
            #expect(!s1.isValid)
            #expect(s2.isValid)
            #expect(r2Cross.value == 11)
            _ = i2.setValue(25)
            #expect(r2Local.value == 27)
            let s2New = Subgraph(graph: g2)
            #expect(s2New.isValid)
            s2New.invalidate()
        }
    }

    @Test func sharedHandleContextMakeSubgraphContextAndInvalidateAllValuesWorkAfterPrimaryInvalidation() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        var evals: [String] = []
        let r1 = s1.apply { g1.makeRule { evals.append("r1"); return evals.count } }
        let r2 = s2.apply { g2.makeRule { evals.append("r2"); return evals.count } }
        #expect(r1.value == 1)
        #expect(r2.value == 2)

        g1.invalidate()

        withExtendedLifetime((g1, g2, s1, s2)) {
            let s2Context = g2.context(of: s2)
            #expect(s2Context == g2.currentContext.subgraphContext)

            let freshCtx = g2.makeSubgraphContext()
            #expect(freshCtx != s2Context)
            #expect(freshCtx != g1.currentContext.subgraphContext)

            g2.invalidateAllValues()
            #expect(r2.value == 3)
            #expect(evals == ["r1", "r2", "r2"])
        }
    }

    @Test func releasingSharedHandleByARCInvalidatesOnlyItsOwnSubgraphs() {
        let g1 = Graph()
        let s1 = Subgraph(graph: g1)
        var notices: [String] = []
        _ = s1.addObserver { notices.append("s1") }
        let s2: Subgraph = {
            let g2 = Graph(shared: g1)
            let s = Subgraph(graph: g2)
            _ = s.addObserver { notices.append("s2") }
            _ = s.apply { Attribute(value: 99) }
            return s
        }()
        withExtendedLifetime((g1, s1, s2)) {
            #expect(notices == ["s2"])
            #expect(s1.isValid)
            #expect(!s2.isValid)
            #expect(g1.counter(for: .nodes) == 0)
        }
    }

    private final class ARCLogBox: @unchecked Sendable {
        var events: [String] = []
    }

    private struct ARCObservedRule: Rule, ObservedAttribute, @unchecked Sendable {
        let tag: String
        let log: ARCLogBox
        var value: Int {
            log.events.append("eval:\(tag)")
            return 1
        }
        mutating func destroy() {
            log.events.append("destroy:\(tag)")
        }
    }

    @Test func releasingPrimaryHandleByARCInvalidatesOnlyItsOwnSubgraphsWhileSharedHandleLives() {
        var notices: [String] = []
        let obsLog = ARCLogBox()
        weak var weakG1: Graph?
        let (g2, s1, s2, i2, r2): (Graph, Subgraph, Subgraph, Attribute<Int>, Attribute<Int>) = {
            let g1 = Graph()
            weakG1 = g1
            let g2 = Graph(shared: g1)
            let s1 = Subgraph(graph: g1)
            let s2 = Subgraph(graph: g2)
            _ = s1.addObserver { notices.append("s1") }
            _ = s2.addObserver { notices.append("s2") }
            let o1 = s1.apply { Attribute(ARCObservedRule(tag: "o1", log: obsLog)) }
            let o2 = s2.apply { Attribute(ARCObservedRule(tag: "o2", log: obsLog)) }
            let i2 = s2.apply { Attribute(value: 20) }
            let r2 = s2.apply { g2.makeRule { i2.value + 2 } }
            #expect(o1.value == 1)
            #expect(o2.value == 1)
            #expect(r2.value == 22)
            return (g2, s1, s2, i2, r2)
        }()

        withExtendedLifetime((g2, s1, s2)) {
            #expect(weakG1 == nil)
            #expect(notices == ["s1"])
            #expect(obsLog.events == ["eval:o1", "eval:o2", "destroy:o1"])
            #expect(!s1.isValid)
            #expect(s2.isValid)
            #expect(g2.counter(for: .nodes) == 3)
            _ = i2.setValue(25)
            #expect(r2.value == 27)
            let s2New = Subgraph(graph: g2)
            #expect(s2New.isValid)
            s2New.invalidate()
        }
    }

    @Test func subgraphCreatedForSharedHandleInsideOtherHandleApplyUsesSharedHandleContextAndNoParent() {
        // Case A1: invalidate g1 first -> s2 survives; then invalidate g2 -> s2 dies.
        do {
            let g1 = Graph()
            let g2 = Graph(shared: g1)
            let s1 = Subgraph(graph: g1)
            let s2 = s1.apply { Subgraph(graph: g2) }
            #expect(s2.graph === g2)
            #expect(s2.graph !== g1)
            #expect(s2.parentCount == 0)
            #expect(s1.childCount == 0)
            g1.invalidate()
            #expect(!s1.isValid)
            #expect(s2.isValid)
            g2.invalidate()
            #expect(!s2.isValid)
            withExtendedLifetime((g1, g2, s1, s2)) {}
        }

        // Case A2: invalidate g2 first -> s2 dies while s1 survives.
        do {
            let g1 = Graph()
            let g2 = Graph(shared: g1)
            let s1 = Subgraph(graph: g1)
            let s2 = s1.apply { Subgraph(graph: g2) }
            g2.invalidate()
            #expect(s1.isValid)
            #expect(!s2.isValid)
            g1.invalidate()
            #expect(!s1.isValid)
            withExtendedLifetime((g1, g2, s1, s2)) {}
        }
    }

    @Test func subgraphsCreatedOnPrimaryAndSharedHandlesReportZeroVisibleParents() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        #expect(s1.parentCount == 0)
        #expect(s2.parentCount == 0)
        #expect(g1.parentCount(of: s2) == 0)
        #expect(g2.parentCount(of: s1) == 0)
        #expect(s1.childCount == 0)
        #expect(s2.childCount == 0)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func addChildAcrossSharedHandlesPropagatesFlagsUpdatesAndSurvivesPrimaryInvalidation() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)

        var evalCount = 0
        let inp = s2.apply { Attribute(value: 5) }
        let r2 = s2.apply { g2.makeRule { evalCount += 1; return inp.value + 10 } }
        r2.flags = AnyAttribute.Flags(rawValue: 1)

        s1.addChild(s2)

        #expect(s1.childCount == 1)
        #expect(s2.parentCount == 1)
        #expect(s1.intersects(flags: AnyAttribute.Flags(rawValue: 1)))
        #expect(s1.isDirty(flags: AnyAttribute.Flags(rawValue: 1)))

        var visited = 0
        s1.forEach(AnyAttribute.Flags(rawValue: 1)) { _ in visited += 1 }
        #expect(visited == 0)

        s1.update(flags: AnyAttribute.Flags(rawValue: 1))
        #expect(evalCount == 1)
        #expect(!s1.isDirty(flags: AnyAttribute.Flags(rawValue: 1)))

        var obs1 = false
        var obs2 = false
        _ = s1.addObserver { obs1 = true }
        _ = s2.addObserver { obs2 = true }
        g1.invalidate()
        #expect(obs1)
        #expect(!obs2)
        #expect(!s1.isValid)
        #expect(s2.isValid)
        #expect(s2.parentCount == 0)
        #expect(r2.value == 15)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func addChildIgnoresAlreadyInvalidatedChildAndInvalidatedSubgraphReportsZeroParentCount() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)

        s2.invalidate()
        s1.addChild(s2)
        #expect(s1.childCount == 0)
        #expect(s2.parentCount == 0)
        #expect(g1.parentCount(of: s2) == 0)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func invalidatingSharedHandleSyntheticRootSubgraphStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let g1 = Graph()
            let g2 = Graph(shared: g1)
            g2.invalidate(g2.rootSubgraph)
            withExtendedLifetime((g1, g2)) {}
        }
    }
}
