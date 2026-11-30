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
}
