import Testing
@testable import SwiftAttributeGraph

/// A `RuleContext` / `AnyRuleContext` built on a non-direct attribute (an `IndirectAttribute` or an offset attribute) used as the
/// reader, against native AttributeGraph (macOS 15.8.3). `_AGGraphGetInputValue` (`0x1b1a6d834`) sends option bit `4` (and the nil
/// reader) to `_AGGraphGetValue`; otherwise a reader with `id & 3 != 0` stops the program through
/// `precondition_failure("non-direct attribute id: %u")` (string `0x1b1a83251`, call `0x1b1a6d95c`; crash stack return address
/// `0x1b1a6d960`). The `WeakAttribute` / `OptionalAttribute` subscripts call it only when there is a target.
///
/// Measured with the probe `lim` (family `nd`, one process per case, Debug = Release): every API below aborts natively (`rc=134`) for
/// an indirect or offset reader, idle or from another rule; option `4`, an empty weak and a nil optional answer without an edge.
@Suite struct ContextNonDirectReaderTests {
    @MainActor static func read(reader: String, api: String, any: Bool) -> String {
        let graph = Graph()
        let a = graph.makeInput(10), tick = graph.makeInput(0)
        let r = graph.makeStatefulRule { (c: inout RuleContext<Int>) in _ = graph.value(of: tick); c.value = 1 }
        _ = graph.value(of: r)
        let x = reader == "direct" ? r : reader == "indirect" ? graph.makeIndirect(r) : graph.withCurrent(graph.rootSubgraph) { r.unsafeOffset(at: 0, as: Int.self) }
        let w = WeakAttribute(a), empty = WeakAttribute<Int>(), o = OptionalAttribute(a), none = OptionalAttribute<Int>()
        let result: String
        if any {
            let c = AnyRuleContext(attribute: x.identifier)
            switch api {
            case "sub": result = "\(c[a])"
            case "cv0": result = "\(c.changedValue(of: a).changed)"
            case "cv1": result = "\(c.changedValue(of: a, options: .inputOptionsUnprefetched).changed)"
            case "cv4": result = "\(c.changedValue(of: a, options: AGValueOptions(rawValue: 4)).changed)"
            case "vf0": result = "\(c.valueAndFlags(of: a).flags.rawValue)"
            case "vf4": result = "\(c.valueAndFlags(of: a, options: AGValueOptions(rawValue: 4)).flags.rawValue)"
            case "weakLive": result = "\(String(describing: c[w]))"
            case "weakNil": result = "\(String(describing: c[empty]))"
            case "optSome": result = "\(String(describing: c[o]))"
            default: result = "\(String(describing: c[none]))"
            }
        } else {
            let c = RuleContext(attribute: x)
            switch api {
            case "sub": result = "\(c[a])"
            case "cv0": result = "\(c.changedValue(of: a).changed)"
            case "cv1": result = "\(c.changedValue(of: a, options: .inputOptionsUnprefetched).changed)"
            case "cv4": result = "\(c.changedValue(of: a, options: AGValueOptions(rawValue: 4)).changed)"
            case "vf0": result = "\(c.valueAndFlags(of: a).flags.rawValue)"
            case "vf4": result = "\(c.valueAndFlags(of: a, options: AGValueOptions(rawValue: 4)).flags.rawValue)"
            case "weakLive": result = "\(String(describing: c[w]))"
            case "weakNil": result = "\(String(describing: c[empty]))"
            case "optSome": result = "\(String(describing: c[o]))"
            default: result = "\(String(describing: c[none]))"
            }
        }
        graph.setValue(30, for: a)
        return "\(result) dirty=\(graph.valueState(of: r).rawValue & 0x1 != 0)"
    }

    /// Native results of the cases that do not abort (`a = 30` afterwards: dirty only if an edge `a -> R` was made).
    @MainActor @Test(arguments: ["indirect", "offset"], [false, true])
    func optionFourAndMissingTargetsAnswerWithoutAnEdge(_ reader: String, _ any: Bool) {
        #expect(Self.read(reader: reader, api: "cv4", any: any) == "false dirty=false")
        #expect(Self.read(reader: reader, api: "vf4", any: any) == "0 dirty=false")
        #expect(Self.read(reader: reader, api: "weakNil", any: any) == "nil dirty=false")
        #expect(Self.read(reader: reader, api: "optNil", any: any) == "nil dirty=false")
    }

    @MainActor @Test(arguments: [false, true])
    func aDirectReaderGetsTheEdge(_ any: Bool) {
        for api in ["sub", "cv0", "cv1", "vf0", "weakLive", "optSome"] {
            #expect(Self.read(reader: "direct", api: api, any: any).hasSuffix("dirty=true"), "\(api)")
        }
    }

    @Test func indirectReaderStopsTheProgram() async {
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "sub", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "cv0", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "cv1", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "vf0", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "weakLive", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "optSome", any: false) } }
    }

    @Test func indirectReaderStopsTheProgramThroughAnyRuleContext() async {
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "sub", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "cv0", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "cv1", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "vf0", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "weakLive", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "indirect", api: "optSome", any: true) } }
    }

    @Test func offsetReaderStopsTheProgram() async {
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "sub", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "cv0", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "cv1", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "vf0", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "weakLive", any: false) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "optSome", any: false) } }
    }

    @Test func offsetReaderStopsTheProgramThroughAnyRuleContext() async {
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "sub", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "cv0", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "cv1", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "vf0", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "weakLive", any: true) } }
        await #expect(processExitsWith: .failure) { _ = await MainActor.run { Self.read(reader: "offset", api: "optSome", any: true) } }
    }

    /// From inside another rule's evaluation (the `upper` cases of the probe), one representative API per reader.
    @Test func nonDirectReaderStopsTheProgramFromAnotherRule() async {
        await #expect(processExitsWith: .failure) {
            await MainActor.run {
                let graph = Graph()
                let a = graph.makeInput(10)
                let r = graph.makeRule { 1 }
                let x = graph.makeIndirect(r)
                let t = graph.makeRule { RuleContext(attribute: x).changedValue(of: a).value }
                _ = graph.value(of: t)
            }
        }
        await #expect(processExitsWith: .failure) {
            await MainActor.run {
                let graph = Graph()
                let a = graph.makeInput(10)
                let r = graph.makeRule { 1 }
                let x = graph.withCurrent(graph.rootSubgraph) { r.unsafeOffset(at: 0, as: Int.self) }
                let t = graph.makeRule { AnyRuleContext(attribute: x.identifier)[a] }
                _ = graph.value(of: t)
            }
        }
    }
}
