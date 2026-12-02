import Testing
@testable import SwiftAttributeGraph

@Suite("AppleNamesCreateTests")
struct AppleNamesCreateTests {
    /// Apple's `AGSubgraphRef.init(graph:)` creates a subgraph independently of the current subgraph [O,
    /// AttributeGraph 15.8.3 disassembly].
    @Test func initWithGraphCreatesASubgraphIndependentOfTheCurrentOne() {
        let graph = Graph()
        let parent = graph.makeSubgraph()
        let child = graph.withCurrent(parent) { Subgraph(graph: graph) }
        #expect(child.isValid)
        #expect(child.parentCount == 0)
        #expect(parent.childCount == 0)

        parent.invalidate()
        #expect(child.isValid)
    }
}
