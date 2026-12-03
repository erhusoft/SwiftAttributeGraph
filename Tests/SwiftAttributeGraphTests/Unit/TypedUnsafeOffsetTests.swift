import Testing
@testable import SwiftAttributeGraph

/// Parity tests for typed `Attribute.unsafeOffset(at:as:)`, backed by native macOS 15.8.3
/// (`_AGGraphCreateOffsetAttribute2` `0x1b1a6d158` -> `create_offset_attribute` `0x1b1a6d07c` ->
/// `AG::Graph::add_indirect_attribute` `0x1b1a55858`).
@Suite struct TypedUnsafeOffsetTests {
    struct Pair: Equatable {
        var x: Int
        var y: Int
    }

    struct Outer: Equatable {
        var head: Int
        var pair: Pair
    }

    struct Empty: Equatable {}

    struct NonPodPair: Equatable {
        var tag: Int
        var label: String
    }

    // MARK: - Stage 1: Creation, counters, valueState, validation, zero-offset shortcut

    @Test func creatingTypedOffsetsDoesNotAddRuleNodesOrChangeValueState() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 10, y: 20)) }
        #expect(g.counter(for: .nodes) == 1)
        #expect(g.counter(for: .createdNodes) == 1)
        #expect(g.counter(for: .changes) == 1)
        #expect(pair.valueState.rawValue == 8)

        let off0: Attribute<Int> = root.apply { pair.unsafeOffset(at: 0, as: Int.self) }
        let off8: Attribute<Int> = root.apply { pair.unsafeOffset(at: 8, as: Int.self) }
        #expect(off0.erased != pair.erased)
        #expect(off0.erased != off8.erased)
        #expect(g.counter(for: .nodes) == 1)
        #expect(g.counter(for: .createdNodes) == 1)
        #expect(g.counter(for: .updates) == 0)
        #expect(g.counter(for: .changes) == 1)
        #expect(off0.valueState.rawValue == 8)
        #expect(off8.valueState.rawValue == 8)

        #expect(off0.value == 10)
        #expect(off8.value == 20)
        #expect(g.counter(for: .nodes) == 1)
        #expect(g.counter(for: .createdNodes) == 1)
        #expect(g.counter(for: .updates) == 0)
        #expect(g.counter(for: .changes) == 1)
        #expect(g.counter(for: .transactions) == 0)
        #expect(off0.valueState.rawValue == 8)
        #expect(off8.valueState.rawValue == 8)
    }

    @Test func zeroOffsetSameSizeOnDirectCreatesDistinctIndirectAttribute() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let a: Attribute<Int> = root.apply { Attribute(value: 5) }
        let off: Attribute<Int> = root.apply { a.unsafeOffset(at: 0, as: Int.self) }
        #expect(off.erased != a.erased)
        #expect(g.counter(for: .nodes) == 1)
        #expect(g.counter(for: .createdNodes) == 1)
        #expect(off.valueState == a.valueState)
        #expect(off.value == 5)
    }

    @Test func zeroOffsetSameSizeOnExistingOffsetShortCircuitsWithoutSubgraph() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 10, y: 20)) }
        let off1: Attribute<Int> = root.apply { pair.unsafeOffset(at: 8, as: Int.self) }
        let off2: Attribute<Int> = root.apply { off1.unsafeOffset(at: 0, as: Int.self) }
        #expect(off2 == off1)
        #expect(g.counter(for: .nodes) == 1)
        #expect(g.counter(for: .createdNodes) == 1)
        #expect(off2.value == 20)

        Subgraph.current = nil
        let off3: Attribute<Int> = off1.unsafeOffset(at: 0, as: Int.self)
        #expect(off3 == off1)
        #expect(off3.value == 20)
    }

    @Test func outOfBoundsOffsetFailsAtCreationWithoutReading() async {
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            _ = root.apply { pair.unsafeOffset(at: 12, as: Int.self) }
        }
    }

    @Test func negativeOffsetFailsAtCreationWithoutReading() async {
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            _ = root.apply { pair.unsafeOffset(at: -8, as: Int.self) }
        }
    }

    // MARK: - Regression controls that already match native

    @Test func creatingTypedOffsetWithoutCurrentSubgraphFails() async {
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            Subgraph.current = nil
            _ = pair.unsafeOffset(at: 8, as: Int.self)
        }
    }

    @Test func zeroSizeTypedOffsetNeverTriggersConsumerOnSourceChange() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offE: Attribute<Empty> = root.apply { pair.unsafeOffset(at: 8, as: Empty.self) }
        let k: Attribute<Int> = root.apply { Attribute(value: 1) }
        var runs = 0
        var lastChanged = false
        let consumer: Attribute<Int> = root.apply {
            g.makeStatefulRule { ctx in
                runs += 1
                let kv = ctx[k]
                let res = ctx.changedValue(of: offE)
                lastChanged = res.changed
                ctx.value = kv * 10 + runs
            }
        }
        #expect(consumer.value == 11)
        #expect(lastChanged == true)
        #expect(runs == 1)

        pair.setValue(Pair(x: 99, y: 88))
        #expect(consumer.value == 11)
        #expect(runs == 1)

        k.setValue(2)
        #expect(consumer.value == 22)
        #expect(lastChanged == false)
        #expect(runs == 2)
    }

    @Test func nonPodMemberViaTypedOffsetReadsAndCutsOutsideRange() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let p: Attribute<NonPodPair> = root.apply {
            Attribute(value: NonPodPair(tag: 1, label: "hello-long-string-heap-allocated-0123456789"))
        }
        let offStr: Attribute<String> = root.apply {
            p.unsafeOffset(at: MemoryLayout<NonPodPair>.offset(of: \.label)!, as: String.self)
        }
        var runs = 0
        let consumer: Attribute<String> = root.apply {
            g.makeRule { runs += 1; return offStr.value }
        }
        #expect(consumer.value == "hello-long-string-heap-allocated-0123456789")
        #expect(runs == 1)

        p.setValue(NonPodPair(tag: 2, label: "hello-long-string-heap-allocated-0123456789"))
        #expect(consumer.value == "hello-long-string-heap-allocated-0123456789")
        #expect(runs == 1)

        p.setValue(NonPodPair(tag: 2, label: "world-long-string-heap-allocated-9876543210"))
        #expect(consumer.value == "world-long-string-heap-allocated-9876543210")
        #expect(runs == 2)
    }

    @Test func invalidatingOffsetSubgraphDoesNotBreakConsumerThatSwitchesBranch() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let subOff = Subgraph(graph: g)
        root.addChild(subOff)
        let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offY: Attribute<Int> = subOff.apply { p.unsafeOffset(at: 8, as: Int.self) }
        let useOff: Attribute<Int> = root.apply { Attribute(value: 1) }
        var runs = 0
        let consumer: Attribute<Int> = root.apply {
            g.makeRule {
                runs += 1
                return useOff.value == 1 ? offY.value : -1
            }
        }
        #expect(consumer.value == 2)
        #expect(runs == 1)

        subOff.invalidate()
        useOff.setValue(0)
        #expect(consumer.value == -1)
        #expect(runs == 2)

        p.setValue(Pair(x: 1, y: 99))
        #expect(consumer.value == -1)
        #expect(runs == 2)
    }

    // MARK: - Stage 2: Range propagation, sticky, redirection, options, non-direct actions, weak safety

    @Test func inputSourceRangeCutStickyAndStickyResetAfterRun() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offY: Attribute<Int> = root.apply { pair.unsafeOffset(at: 8, as: Int.self) }
        var runs = 0
        var lastCV: (Int, Bool) = (-1, false)
        let r: Attribute<Int> = root.apply {
            g.makeStatefulRule { ctx in
                runs += 1
                let res = ctx.changedValue(of: offY)
                lastCV = (res.value, res.changed)
                ctx.value = res.value + runs * 100
            }
        }
        #expect(r.value == 102)
        #expect(lastCV == (2, true))
        #expect(runs == 1)

        // Outside range: cuts off.
        pair.setValue(Pair(x: 99, y: 2))
        #expect(offY.valueState.rawValue & 0x0B == 8)
        #expect(r.valueState.rawValue & 0x0B == 9)
        #expect(r.value == 102)
        #expect(runs == 1)

        // Inside range: re-evaluates.
        pair.setValue(Pair(x: 99, y: 7))
        #expect(r.value == 207)
        #expect(lastCV == (7, true))
        #expect(runs == 2)

        // Outside range AFTER a previous inside change: sticky bit must have cleared at end of run 2.
        pair.setValue(Pair(x: 123, y: 7))
        #expect(r.value == 207)
        #expect(runs == 2)

        // Sticky A -> B -> A before read: re-evaluates.
        pair.setValue(Pair(x: 123, y: 8))
        pair.setValue(Pair(x: 123, y: 7))
        #expect(offY.valueState.rawValue & 0x0B == 8)
        #expect(r.value == 307)
        #expect(lastCV == (7, true))
        #expect(runs == 3)
    }

    @Test func ruleSourceRangeCutAndStickyChanged() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let x: Attribute<Int> = root.apply { Attribute(value: 1) }
        let y: Attribute<Int> = root.apply { Attribute(value: 2) }
        var srcRuns = 0
        let srcRule: Attribute<Pair> = root.apply {
            g.makeRule { srcRuns += 1; return Pair(x: x.value, y: y.value) }
        }
        let offY: Attribute<Int> = root.apply { srcRule.unsafeOffset(at: 8, as: Int.self) }
        var rRuns = 0
        let r: Attribute<Int> = root.apply {
            g.makeStatefulRule { ctx in
                rRuns += 1
                let res = ctx.changedValue(of: offY)
                ctx.value = res.value + rRuns * 100
            }
        }
        #expect(r.value == 102)
        #expect(srcRuns == 1 && rRuns == 1)

        // Outside range.
        x.setValue(50)
        #expect(r.value == 102)
        #expect(srcRuns == 2 && rRuns == 1)

        // Inside range.
        y.setValue(7)
        #expect(r.value == 207)
        #expect(srcRuns == 3 && rRuns == 2)

        // Sticky on rule source: y=8 -> eval srcRule -> y=7 -> eval srcRule -> read r.
        y.setValue(8)
        _ = srcRule.value
        y.setValue(7)
        _ = srcRule.value
        #expect(offY.valueState.rawValue & 0x0B == 8)
        #expect(r.value == 307)
        #expect(srcRuns == 5 && rRuns == 3)
    }

    @Test func chainedTypedOffsetAndRedirectingIndirectSourceWithSameFieldValue() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let outer: Attribute<Outer> = root.apply { Attribute(value: Outer(head: 1, pair: Pair(x: 10, y: 20))) }
        let mid: Attribute<Pair> = root.apply { outer.unsafeOffset(at: MemoryLayout<Outer>.offset(of: \.pair)!, as: Pair.self) }
        let leaf: Attribute<Int> = root.apply { mid.unsafeOffset(at: MemoryLayout<Pair>.offset(of: \.y)!, as: Int.self) }

        var r1Runs = 0
        let r1: Attribute<Int> = root.apply { g.makeRule { r1Runs += 1; return leaf.value } }
        #expect(r1.value == 20 && r1Runs == 1)

        outer.setValue(Outer(head: 9, pair: Pair(x: 99, y: 20)))
        #expect(r1.value == 20 && r1Runs == 1)

        outer.setValue(Outer(head: 9, pair: Pair(x: 99, y: 30)))
        #expect(r1.value == 30 && r1Runs == 2)

        // Typed offset over IndirectAttribute: redirecting to another source with the same field value still marks changed.
        let p1: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let p2: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 100, y: 2)) }
        var ind: IndirectAttribute<Pair> = root.apply { IndirectAttribute(source: p1) }
        let indOffY: Attribute<Int> = root.apply { ind.projectedValue.unsafeOffset(at: 8, as: Int.self) }
        var r2Runs = 0
        let r2: Attribute<Int> = root.apply { g.makeRule { r2Runs += 1; return indOffY.value } }
        #expect(r2.value == 2 && r2Runs == 1)

        p1.setValue(Pair(x: 5, y: 2))
        #expect(r2.value == 2 && r2Runs == 1)

        ind.source = p2
        #expect(r2.value == 2 && r2Runs == 2)

        p2.setValue(Pair(x: 200, y: 2))
        #expect(r2.value == 2 && r2Runs == 2)

        p2.setValue(Pair(x: 200, y: 7))
        #expect(r2.value == 7 && r2Runs == 3)
    }

    @Test func typedOffsetOverMutableIndirectValidatesAgainstTerminalContainer() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let pair: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 20)) }
        let word: Attribute<UInt64> = root.apply {
            pair.unsafeOffset(at: MemoryLayout<Pair>.offset(of: \.y)!, as: UInt64.self)
        }
        let indirect: IndirectAttribute<UInt64> = root.apply { IndirectAttribute(source: word) }
        let low: Attribute<UInt32> = root.apply {
            indirect.projectedValue.unsafeOffset(at: 0, as: UInt32.self)
        }

        #expect(low.value == 20)
    }

    @Test func changedValueOutsideRuleAndWithNoDependencyMatchesTerminalSource() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offInp: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }

        let c1 = offInp.changedValue(options: [])
        let c2 = offInp.changedValue(options: AGValueOptions(rawValue: 4))
        #expect(c1.value == 2 && c1.changed == false)
        #expect(c2.value == 2 && c2.changed == false)
        p.setValue(Pair(x: 9, y: 2))
        let c3 = offInp.changedValue(options: [])
        #expect(c3.value == 2 && c3.changed == false)
        p.setValue(Pair(x: 9, y: 7))
        let c4 = offInp.changedValue(options: [])
        let c5 = offInp.changedValue(options: AGValueOptions(rawValue: 4))
        #expect(c4.value == 7 && c4.changed == false)
        #expect(c5.value == 7 && c5.changed == false)

        // Over a rule source: native `value_ref` reports `changed == true` whenever `srcRule` updates and changes value.
        let x: Attribute<Int> = root.apply { Attribute(value: 1) }
        let y: Attribute<Int> = root.apply { Attribute(value: 2) }
        var srcRuns = 0
        let srcRule: Attribute<Pair> = root.apply {
            g.makeRule { srcRuns += 1; return Pair(x: x.value, y: y.value) }
        }
        let offRule: Attribute<Int> = root.apply { srcRule.unsafeOffset(at: 8, as: Int.self) }
        let r1 = offRule.changedValue(options: [])
        let r2 = offRule.changedValue(options: [])
        #expect(r1.value == 2 && r1.changed == true)
        #expect(r2.value == 2 && r2.changed == false)
        x.setValue(5)
        let r3 = offRule.changedValue(options: [])
        #expect(r3.value == 2 && r3.changed == true)
        y.setValue(8)
        let r4 = offRule.changedValue(options: AGValueOptions(rawValue: 4))
        #expect(r4.value == 8 && r4.changed == true)
        #expect(srcRuns == 3)
    }

    @Test func unprefetchedOptionOverInputAndRuleTypedOffsets() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offY: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }
        var rRuns = 0
        var lastFlags: UInt32 = 0
        let r: Attribute<Int> = root.apply {
            g.makeStatefulRule { ctx in
                rRuns += 1
                let res = ctx.valueAndFlags(of: offY, options: [.inputOptionsUnprefetched])
                lastFlags = res.flags.rawValue
                ctx.value = res.value + rRuns * 10
            }
        }
        #expect(r.value == 12 && lastFlags == 1 && rRuns == 1)

        // Input source changed outside range: terminal input is clean and edge is not changed -> consumer cuts off.
        p.setValue(Pair(x: 9, y: 2))
        #expect(r.value == 12 && rRuns == 1)

        // Input source changed inside range: consumer re-runs.
        p.setValue(Pair(x: 9, y: 7))
        #expect(r.value == 27 && lastFlags == 1 && rRuns == 2)

        // Rule source: unprefetched edge runs consumer while source rule is dirty; inside body, reading updates rule and
        // outside-range change reports flags=0 while inside-range change reports flags=1.
        let x: Attribute<Int> = root.apply { Attribute(value: 1) }
        let y: Attribute<Int> = root.apply { Attribute(value: 2) }
        var sRuns = 0
        var r2Runs = 0
        var flags2: UInt32 = 0
        let sRule: Attribute<Pair> = root.apply { g.makeRule { sRuns += 1; return Pair(x: x.value, y: y.value) } }
        let offRule: Attribute<Int> = root.apply { sRule.unsafeOffset(at: 8, as: Int.self) }
        let r2: Attribute<Int> = root.apply {
            g.makeStatefulRule { ctx in
                r2Runs += 1
                let res = ctx.valueAndFlags(of: offRule, options: [.inputOptionsUnprefetched])
                flags2 = res.flags.rawValue
                ctx.value = res.value + r2Runs * 10
            }
        }
        #expect(r2.value == 12 && flags2 == 1 && sRuns == 1 && r2Runs == 1)
        x.setValue(5)
        #expect(r2.value == 22 && flags2 == 0 && sRuns == 2 && r2Runs == 2)
        y.setValue(7)
        #expect(r2.value == 37 && flags2 == 1 && sRuns == 3 && r2Runs == 3)
    }

    @Test func explicitContextReaderReadingTypedOffsetRespectsRange() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offY: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }
        var tRuns = 0
        let k: Attribute<Int> = root.apply { Attribute(value: 1) }
        let t: Attribute<Int> = root.apply { g.makeRule { tRuns += 1; return tRuns } }
        var cv1: (Int, Bool) = (-1, true)
        var cv2: (Int, Bool) = (-1, true)
        var cv3: (Int, Bool) = (-1, false)
        var step = 0
        let d: Attribute<Int> = root.apply {
            g.makeRule {
                let kv = k.value
                if step == 1 {
                    let res = RuleContext(attribute: t).changedValue(of: offY)
                    cv1 = (res.value, res.changed)
                } else if step == 2 {
                    let res = RuleContext(attribute: t).changedValue(of: offY)
                    cv2 = (res.value, res.changed)
                } else if step == 3 {
                    let res = AnyRuleContext(attribute: t.erased).changedValue(of: offY)
                    cv3 = (res.value, res.changed)
                }
                return kv
            }
        }
        _ = t.value
        _ = d.value

        step = 1; k.setValue(2); _ = d.value
        #expect(cv1 == (2, false))

        p.setValue(Pair(x: 9, y: 2))
        step = 2; k.setValue(3); _ = d.value
        #expect(cv2 == (2, false))
        _ = t.value
        #expect(tRuns == 1)

        p.setValue(Pair(x: 9, y: 7))
        step = 3; k.setValue(4); _ = d.value
        #expect(cv3 == (7, true))
        _ = t.value
        #expect(tRuns == 2)
    }

    @Test func setValueAndInvalidateValueRejectTypedOffsetAsNonDirect() async {
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            let offY: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }
            _ = offY.setValue(99)
        }
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            let offY: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }
            _ = offY.value
            _ = offY.setValue(99)
        }
        await #expect(processExitsWith: .failure) {
            let g = Graph()
            let root = Subgraph(graph: g)
            let p: Attribute<Pair> = root.apply { Attribute(value: Pair(x: 1, y: 2)) }
            let offY: Attribute<Int> = root.apply { p.unsafeOffset(at: 8, as: Int.self) }
            _ = offY.value
            offY.invalidateValue()
        }
    }

    @Test func weakAttributeOfTypedOffsetReturnsNilWhenSourceSubgraphIsInvalidated() {
        let g = Graph()
        let root = Subgraph(graph: g)
        let subSrc = Subgraph(graph: g)
        let subOff = Subgraph(graph: g)
        root.addChild(subSrc)
        root.addChild(subOff)
        let p: Attribute<Pair> = subSrc.apply { Attribute(value: Pair(x: 1, y: 2)) }
        let offY: Attribute<Int> = subOff.apply { p.unsafeOffset(at: 8, as: Int.self) }
        let wOff = WeakAttribute(offY)

        #expect(offY.subgraph == subOff)
        #expect(wOff.attribute != nil)
        #expect(wOff.value == 2)

        subSrc.invalidate()
        #expect(wOff.attribute != nil)
        #expect(wOff.value == nil)
        #expect(wOff.changedValue() == nil)
    }
}
