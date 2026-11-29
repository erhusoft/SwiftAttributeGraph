import Testing
@testable import SwiftAttributeGraph

/// Native 15.8.3, `ver42:G2.3a/3b`: update gates belong to each subgraph, not to the dirty nodes left by cancellation.
@Suite struct SubgraphDirtyUpdateGateTests {
    /// Native `late-dirty-link`: own and descendant dirty flags enter a new parent, across contexts too.
    @Test(arguments: [false, true], [false, true])
    func linkingAnAlreadyDirtySubtreeMarksItsNewParent(descendant: Bool, shared: Bool) {
        let graph = Graph()
        let context = shared ? Graph(shared: graph) : graph
        let parent = graph.makeSubgraph()
        let child = context.makeSubgraph()
        let leaf = descendant ? context.makeSubgraph(parent: child) : child
        let input = context.withCurrent(leaf) { context.makeInput(4) }
        var runs = 0
        let rule = context.withCurrent(leaf) { context.makeRule { runs += 1; return input.value } }
        rule.flags = .init(rawValue: 1)
        #expect(!parent.isDirty(flags: .init(rawValue: 1)))
        #expect(child.isDirty(flags: .init(rawValue: 1)))
        parent.addChild(child)
        #expect(parent.isDirty(flags: .init(rawValue: 1)))
        parent.update(flags: .init(rawValue: 1))
        #expect(runs == 1)
        #expect(!parent.isDirty(flags: .init(rawValue: 1)))
        parent.invalidate()
        // A child in another context survives its parent's invalidation.
        if child.isValid { child.invalidate() }
        #expect(graph.nodeCount == 0)
    }

    @Test func updatingALateLinkedDirtySubtreeTwentyThousandLevelsDeepIsIterative() {
        let graph = Graph()
        let parent = graph.makeSubgraph()
        let top = graph.makeSubgraph()
        var leaf = top
        for _ in 0..<20_000 { leaf = graph.makeSubgraph(parent: leaf) }
        let input = graph.withCurrent(leaf) { Attribute(value: 4) }
        var runs = 0
        let rule = graph.withCurrent(leaf) { graph.makeRule { runs += 1; return input.value } }
        rule.flags = .init(rawValue: 1)
        parent.addChild(top)
        #expect(parent.isDirty(flags: .init(rawValue: 1)))
        parent.update(flags: .init(rawValue: 1))
        #expect(runs == 1)
        #expect(!parent.isDirty(flags: .init(rawValue: 1)))
        parent.invalidate()
        #expect(graph.nodeCount == 0)
    }

    @Test func repeatingAnUpdateDoesNotRetryACancelledNodeAfterItsSubgraphFlagsWereCleared() {
        let graph = Graph()
        let sources = graph.makeSubgraph()
        let scope = graph.makeSubgraph()
        let input = graph.withCurrent(sources) { Attribute(value: 1) }
        var cancel = false
        var runs = 0
        let rule = graph.withCurrent(scope) {
            graph.makeRule { [unowned graph] in
                runs += 1
                let value = input.value
                if cancel { graph.cancelUpdate() }
                return value + runs
            }
        }
        rule.flags = .init(rawValue: 1)
        scope.update(flags: .init(rawValue: 1))
        graph.setValue(2, for: input)
        cancel = true
        scope.update(flags: .init(rawValue: 1))
        #expect(runs == 2)
        #expect(rule.valueState.rawValue == 89)
        #expect(!scope.isDirty(flags: .init(rawValue: 1)))
        cancel = false
        scope.update(flags: .init(rawValue: 1))
        #expect(runs == 2)
        #expect(rule.valueState.rawValue == 89)
        scope.invalidate()
        sources.invalidate()
        #expect(graph.nodeCount == 0)
    }

    @Test func updatingADirtyParentSkipsACleanChildThatStillOwnsACancelledNode() {
        let graph = Graph()
        let sources = graph.makeSubgraph()
        let parent = graph.makeSubgraph()
        let child = graph.makeSubgraph(parent: parent)
        let a = graph.withCurrent(sources) { Attribute(value: 1) }
        let b = graph.withCurrent(sources) { Attribute(value: 10) }
        var log: [String] = []
        var cancel = false
        let parentRule = graph.withCurrent(parent) {
            graph.makeRule { log.append("parent"); return a.value }
        }
        let childRule = graph.withCurrent(child) {
            graph.makeRule { [unowned graph] in
                log.append("child")
                let value = b.value
                if cancel { graph.cancelUpdate() }
                return value
            }
        }
        parentRule.flags = .init(rawValue: 1)
        childRule.flags = .init(rawValue: 1)
        parent.update(flags: .init(rawValue: 1))
        graph.setValue(11, for: b)
        cancel = true
        child.update(flags: .init(rawValue: 1))
        #expect(!child.isDirty(flags: .init(rawValue: 1)))
        #expect(childRule.valueState.rawValue == 89)
        cancel = false
        graph.setValue(2, for: a)
        log.removeAll()
        parent.update(flags: .init(rawValue: 1))
        #expect(log == ["parent"])
        #expect(childRule.valueState.rawValue == 89)
        parent.invalidate()
        sources.invalidate()
        #expect(graph.nodeCount == 0)
    }
}
