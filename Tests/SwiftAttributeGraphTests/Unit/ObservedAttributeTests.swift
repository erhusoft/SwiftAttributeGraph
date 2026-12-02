import Testing
@testable import SwiftAttributeGraph

@Suite("ObservedAttributeTests")
struct ObservedAttributeTests {
    struct TestObservedBody: ObservedAttribute {
        var onUpdate: () -> Void = {}
        var onDestroy: () -> Void = {}

        mutating func destroy() {
            onDestroy()
        }
    }

    @Test
    func observedAttributeConformanceDefaults() {
        #expect(TestObservedBody._hasDestroySelf == true)
        
        var destroyed = false
        var body = TestObservedBody(onDestroy: {
            destroyed = true
        })

        withUnsafeMutablePointer(to: &body) { ptr in
            TestObservedBody._destroySelf(UnsafeMutableRawPointer(ptr))
        }

        #expect(destroyed == true)
    }

    @Test
    func observedAttributeBodyFlagsAndModeDefaults() {
        #expect(TestObservedBody.flags == [.mainThread])   // native raw 8 (oracle scenario f6)
        #expect(TestObservedBody.comparisonMode == .equatableUnlessPOD)   // native mode 2 (f6)
    }

    private final class LogBox: @unchecked Sendable {
        var events: [String] = []
    }

    private struct ObservedRule: Rule, ObservedAttribute, @unchecked Sendable {
        let tag: String
        let log: LogBox
        var value: Int {
            log.events.append("eval:\(tag)")
            return 1
        }
        mutating func destroy() {
            log.events.append("destroy:\(tag)")
        }
    }

    @Test
    func observedRuleDestroyRunsOnSubgraphInvalidation() {
        let g = Graph()
        let s = Subgraph(graph: g)
        let log = LogBox()
        let r = s.apply { Attribute(ObservedRule(tag: "r1", log: log)) }
        #expect(r.value == 1)
        s.invalidate()
        withExtendedLifetime((g, s)) {
            #expect(log.events == ["eval:r1", "destroy:r1"])
        }
    }

    @Test
    func observedRuleDestroyRunsOnSharedContextInvalidation() {
        let g1 = Graph()
        let g2 = Graph(shared: g1)
        let s1 = Subgraph(graph: g1)
        let s2 = Subgraph(graph: g2)
        let log = LogBox()
        let r1 = s1.apply { Attribute(ObservedRule(tag: "r1", log: log)) }
        let r2 = s2.apply { Attribute(ObservedRule(tag: "r2", log: log)) }
        #expect(r1.value == 1)
        #expect(r2.value == 1)

        g2.invalidate()
        #expect(log.events == ["eval:r1", "eval:r2", "destroy:r2"])

        g1.invalidate()
        withExtendedLifetime((g1, g2, s1, s2)) {
            #expect(log.events == ["eval:r1", "eval:r2", "destroy:r2", "destroy:r1"])
        }
    }

    @Test
    func observedRuleDestroyRunsWhenGraphReleasesItsImplicitRootSubgraph() {
        let log = LogBox()
        var graph: Graph? = Graph()
        let rule = graph!.makeRule(ObservedRule(tag: "root", log: log))
        #expect(rule.value == 1)

        graph = nil

        #expect(log.events == ["eval:root", "destroy:root"])
    }
}
