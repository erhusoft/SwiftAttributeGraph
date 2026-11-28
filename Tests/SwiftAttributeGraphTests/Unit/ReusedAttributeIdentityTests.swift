import Testing
@testable import SwiftAttributeGraph

/// Native AttributeGraph names an attribute by its offset in the data table, with no generation: the slot of a freed attribute is given to the
/// next one that is created, and a handle to the dead attribute then equals the new one. Seeds 2366 and 2631 of the fuzzer (`FUZZ_CACHED`)
/// show it through a cached rule whose key holds an attribute: native finds the entry with the new attribute, because it equals the old one.
@Suite struct ReusedAttributeIdentityTests {
    struct CachedRule: Rule, Hashable {
        let key: Int
        let input: Attribute<Int>
        var value: Int { input.value }
    }

    @Test func aHandleToAFreedAttributeEqualsTheNextAttributeThatTakesItsSlot() {
        let graph = Graph(); let first = graph.makeSubgraph()
        let old = graph.withCurrent(first) { Attribute(value: 1) }
        first.invalidate()
        let second = graph.makeSubgraph()
        let new = graph.withCurrent(second) { Attribute(value: 2) }
        #expect(old.id.index == new.id.index)
        #expect(old == new)
        #expect(old.hashValue == new.hashValue)
        #expect(old.erased == new.erased)
    }

    @Test func twoAttributesOfDifferentSlotsStayDifferent() {
        let graph = Graph(); let sg = graph.makeSubgraph()
        let a = graph.withCurrent(sg) { Attribute(value: 1) }
        let b = graph.withCurrent(sg) { Attribute(value: 1) }
        #expect(a != b)
    }

    @Test func aCachedRuleKeyedByAnAttributeIsFoundAgainWithTheAttributeThatReusedItsSlot() {
        let graph = Graph(); let owner = graph.makeSubgraph(); let sources = graph.makeSubgraph()
        let old = graph.withCurrent(sources) { Attribute(value: 14) }
        let first = graph.withCurrent(owner) { CachedRule(key: 1, input: old).cachedValue(owner: nil) }
        #expect(first == 14)
        sources.invalidate()
        let other = graph.makeSubgraph()
        let new = graph.withCurrent(other) { Attribute(value: -5) }
        let again = graph.withCurrent(owner) { CachedRule(key: 1, input: new).cachedValueIfExists(owner: nil) }
        #expect(again == 14)
    }

    @Test func aFreedAttributeDoesNotEqualANewOneThatLandsAtAnotherOffset() {
        let graph = Graph(); let live = graph.makeSubgraph(); let doomed = graph.makeSubgraph()
        let anchor = graph.withCurrent(live) { Attribute(value: 0) }
        let old = graph.withCurrent(doomed) { Attribute(value: 1) }
        doomed.invalidate()
        let new = graph.withCurrent(live) { Attribute(value: 2) }
        #expect(graph.nativeOffset(of: old.erased) == 1048)
        #expect(graph.nativeOffset(of: new.erased) == 576)
        #expect(old != new)
        #expect(anchor != new)
    }

    @Test func aCachedRuleKeyedByAnAttributeIsNotFoundWithAnAttributeAtAnotherOffset() {
        let graph = Graph(); let owner = graph.makeSubgraph(); let sources = graph.makeSubgraph(); let live = graph.makeSubgraph()
        _ = graph.withCurrent(live) { Attribute(value: 0) }
        let old = graph.withCurrent(sources) { Attribute(value: 14) }
        _ = graph.withCurrent(owner) { CachedRule(key: 1, input: old).cachedValue(owner: nil) }
        sources.invalidate()
        let other = graph.withCurrent(live) { Attribute(value: -5) }
        let found = graph.withCurrent(owner) { CachedRule(key: 1, input: other).cachedValueIfExists(owner: nil) }
        #expect(found == nil)
    }
}
