import Testing
@testable import SwiftAttributeGraph

/// `Attribute.valueAndFlags(options:)` and `AGChangedValueFlags`. Measured with the `value-and-flags` scenario on macOS 15.8:
/// outside a rule the flags are 0; inside a rule the `changed` bit is set on the first run and after the input changes.
@Suite struct AttributeValueAndFlagsTests {
    @Test func rawValuesMatchTheHeader() {
        #expect(AGChangedValueFlags.changed.rawValue == 1 << 0)
        #expect(AGChangedValueFlags.requiresMainThread.rawValue == 1 << 1)
    }

    @Test func outsideARuleTheFlagsAreZero() {
        let graph = Graph()
        let input = graph.makeInput(1)
        graph.setValue(2, for: input)
        let read = input.valueAndFlags()
        #expect(read.value == 2)
        #expect(read.flags == [])
    }

    @Test func insideARuleTheChangedBitFollowsTheInput() {
        let graph = Graph()
        let source = graph.makeInput(1)
        var flags: [AGChangedValueFlags] = []
        let rule = graph.makeRule { () -> Int in
            let read = source.valueAndFlags()
            flags.append(read.flags)
            return read.value
        }
        _ = graph.value(of: rule)
        graph.setValue(2, for: source)
        _ = graph.value(of: rule)
        #expect(flags == [.changed, .changed])
    }

    private final class RefBox {
        let n: Int
        init(_ n: Int) { self.n = n }
    }

    private struct RefPair {
        var box: RefBox
        var num: Int
    }

    private struct RefProducer: Rule {
        @Attribute var x: Int
        var value: RefBox { RefBox(x + 1) }
    }

    private struct AsyncRefProducer: Rule {
        static var flags: AttributeTypeFlags { [.mainThread, .asyncThread] }
        @Attribute var x: Int
        var value: RefBox { RefBox(x + 1) }
    }

    private struct PairProducer: Rule {
        @Attribute var x: Int
        var value: RefPair { RefPair(box: RefBox(x + 1), num: x + 2) }
    }

    private struct IntProducer: Rule {
        @Attribute var x: Int
        var value: Int { x + 1 }
    }

    private struct NonMainReader<T>: Rule {
        static var flags: AttributeTypeFlags { [] }
        var target: Attribute<T>
        var trigger: Attribute<Int>
        var options: AGValueOptions
        var record: (T, AGChangedValueFlags) -> Void
        var value: Int {
            _ = trigger.value
            let (v, f) = target.valueAndFlags(options: options)
            record(v, f)
            return 1
        }
    }

    @Test func syncMainRefOnMainThreadNonPODRuleEmitsRequiresMainThreadAndMarksReaderState() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var seen: [AGChangedValueFlags] = []
        sub.apply {
            let x = Attribute(value: 10)
            let prod = Attribute(RefProducer(x: x))
            let trig = Attribute(value: 0)
            let reader = Attribute(NonMainReader(target: prod, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                seen.append(f)
            })
            #expect(reader.valueState.rawValue & 0x40 == 0)
            _ = reader.value
            #expect(reader.valueState.rawValue == 72)
            trig.setValue(1)
            _ = reader.value
            #expect(reader.valueState.rawValue == 72)
        }
        #expect(seen == [[.changed, .requiresMainThread], [.requiresMainThread]])
    }

    @Test func syncMainRefControlsDoNotEmitRequiresMainThread() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var podFlags: [AGChangedValueFlags] = []
        var asyncFlags: [AGChangedValueFlags] = []
        var noOptFlags: [AGChangedValueFlags] = []
        var inputRefFlags: [AGChangedValueFlags] = []
        sub.apply {
            let x = Attribute(value: 10)
            let trig = Attribute(value: 0)

            let intProd = Attribute(IntProducer(x: x))
            let rPod = Attribute(NonMainReader(target: intProd, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                podFlags.append(f)
            })
            _ = rPod.value

            let asyncProd = Attribute(AsyncRefProducer(x: x))
            let rAsync = Attribute(NonMainReader(target: asyncProd, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                asyncFlags.append(f)
            })
            _ = rAsync.value

            let refProd = Attribute(RefProducer(x: x))
            let rNoOpt = Attribute(NonMainReader(target: refProd, trigger: trig, options: []) { _, f in
                noOptFlags.append(f)
            })
            _ = rNoOpt.value

            let refInput = Attribute(value: RefBox(10))
            let rInput = Attribute(NonMainReader(target: refInput, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                inputRefFlags.append(f)
            })
            _ = rInput.value

            // Outside a rule, syncMainRef never emits requiresMainThread.
            let outside = refProd.valueAndFlags(options: .inputOptionsSyncMainRef)
            #expect(!outside.flags.contains(.requiresMainThread))
            #expect(rPod.valueState.rawValue & 0x40 == 0)
            #expect(rAsync.valueState.rawValue & 0x40 == 0)
            #expect(rNoOpt.valueState.rawValue & 0x40 == 0)
            #expect(rInput.valueState.rawValue & 0x40 == 0)
        }
        #expect(podFlags == [[.changed]])
        #expect(asyncFlags == [[.changed]])
        #expect(noOptFlags == [[.changed]])
        #expect(inputRefFlags == [[.changed]])
    }

    @Test func syncMainRefResolvesThroughIndirectAndOffsetAttributes() {
        let graph = Graph()
        let sub = Subgraph(graph: graph)
        var indFlags: [AGChangedValueFlags] = []
        var offRefFlags: [AGChangedValueFlags] = []
        var offIntFlags: [AGChangedValueFlags] = []
        sub.apply {
            let x = Attribute(value: 10)
            let trig = Attribute(value: 0)
            let prod = Attribute(PairProducer(x: x))

            let ind = IndirectAttribute(source: prod)
            let rInd = Attribute(NonMainReader(target: ind.projectedValue, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                indFlags.append(f)
            })
            _ = rInd.value
            #expect(rInd.valueState.rawValue == 72)

            let offBox = prod.unsafeOffset(at: MemoryLayout<RefPair>.offset(of: \.box)!, as: RefBox.self)
            let rOffRef = Attribute(NonMainReader(target: offBox, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                offRefFlags.append(f)
            })
            _ = rOffRef.value
            #expect(rOffRef.valueState.rawValue == 72)

            let offNum = prod.unsafeOffset(at: MemoryLayout<RefPair>.offset(of: \.num)!, as: Int.self)
            let rOffInt = Attribute(NonMainReader(target: offNum, trigger: trig, options: .inputOptionsSyncMainRef) { _, f in
                offIntFlags.append(f)
            })
            _ = rOffInt.value
            #expect(rOffInt.valueState.rawValue == 8)
        }
        #expect(indFlags == [[.changed, .requiresMainThread]])
        #expect(offRefFlags == [[.changed, .requiresMainThread]])
        #expect(offIntFlags == [[.changed]])
    }
}
