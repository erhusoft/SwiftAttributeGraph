import Testing
@testable import SwiftAttributeGraph

/// `Graph.onInvalidation(_:)` (Swift interface, over `AGGraphSetInvalidationCallback` of the default context). Measured
/// with `graph-on-invalidation` on macOS 15.8: writes and re-reads inside one context send no notice, and a subgraph
/// invalidation sends none either. The notice needs a cross-context edge (`shared-context-invalidation-callback`).
@Suite struct GraphOnInvalidationTests {
    @Test func sameContextWritesAndSubgraphInvalidationSendNoNotice() {
        let graph = Graph()
        var notices = 0
        graph.onInvalidation { _ in notices += 1 }
        let source = graph.makeInput(1)
        let rule = graph.makeRule { graph.value(of: source) + 1 }
        _ = graph.value(of: rule)
        graph.setValue(2, for: source)
        _ = graph.value(of: rule)
        graph.setValue(3, for: source)
        let subgraph = graph.makeSubgraph()
        _ = graph.withCurrent(subgraph) { graph.makeInput(4) }
        subgraph.invalidate()
        #expect(notices == 0)
    }

    @Test func liveGraphAcceptsSetInvalidationCallbackAcrossSharedContexts() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let source = s1.apply { Attribute(value: 1) }
        let r2 = s2.apply { g2.makeRule { source.value + 1 } }
        let r3 = s2.apply { g2.makeRule { r2.value + 1 } }
        var notified = 0
        g2.setInvalidationCallback { _ in notified += 1 }
        #expect(r3.value == 3)
        g1.setValue(2, for: source)
        #expect(notified == 1)
        withExtendedLifetime((g1, g2, s1, s2)) {}
    }

    @Test func setInvalidationCallbackAfterInvalidateStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            graph.invalidate()
            graph.setInvalidationCallback { _ in }
        }
    }

    @Test func onInvalidationAfterInvalidateStopsTheProgram() async {
        await #expect(processExitsWith: .failure) {
            let graph = Graph()
            graph.invalidate()
            graph.onInvalidation { _ in }
        }
    }
}
