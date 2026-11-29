import Testing
@testable import SwiftAttributeGraph

@Suite struct CachedValueForEachCollectionTests {
    struct Key: Rule, Hashable {
        let id: Int
        var value: Int { id * 10 }
    }

    /// Native cache-collection: a matching traversal ages parked entries; a hit revives only its own entry.
    @Test(arguments: [false, true])
    func matchingTraversalMakesAnUntouchedEntryRecyclable(matches: Bool) {
        let graph = Graph()
        let scope = graph.makeSubgraph()
        let marker = graph.withCurrent(scope) { graph.makeInput(1) }
        marker.flags = .init(rawValue: 1)
        graph.withCurrent(scope) {
            _ = Key(id: 1).cachedValue(owner: nil)
            _ = Key(id: 2).cachedValue(owner: nil)
        }
        graph.forEach(in: scope, flags: .init(rawValue: matches ? 1 : 2)) { _ in }
        graph.withCurrent(scope) {
            #expect(Key(id: 1).cachedValue(owner: nil) == 10)
            _ = Key(id: 3).cachedValue(owner: nil)
            #expect(Key(id: 1).cachedValueIfExists(owner: nil) == 10)
            #expect((Key(id: 2).cachedValueIfExists(owner: nil) == nil) == matches)
        }
        scope.invalidate()
        #expect(graph.nodeCount == 0)
    }
}
