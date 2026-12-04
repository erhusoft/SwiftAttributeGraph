import Foundation
import Testing
@testable import SwiftAttributeGraph

/// `AGPrefetchCompareValues` (`0x1b1a51da0`; Swift: `__AGPrefetchCompareValues(_:_:_:)`) is `LayoutDescriptor::fetch` on heap mode 0:
/// it asks `TypeDescriptorCache::fetch` (`0x1b1a62c90`) for the entry (type, low byte of the options) that `compareValues`, input writes
/// and rule outputs use. A miss with asynchronous layouts records the entry as pending, queues it by `priority` and returns null; with
/// `fetchLayoutsSynchronously` (`0x200`) it builds the layout at once and returns it. The descriptor is `1` when the layout is the bytes.
///
/// Native lines measured on macOS 15.8.3 (Debug and Release, 3 of 3 fresh processes, 100 ms between steps) in
/// `tools/GraphContinuationProbe/Results/LayoutCacheKey-2026-12-03` (`out9/`, `out10/`). The engine publishes a layout right after the
/// miss, so its second request stands for native's after the background queue ran. Each test whose result depends on the cache uses a
/// type of its own.
@Suite struct PrefetchCompareValuesTests {
    typealias Fixture = RuleComparisonModeTests.Fixture
    typealias Producer2 = RuleComparisonModeTests.Producer2

    @inline(never) static func fresh(_ count: Int) -> [Int] { (1...count).map { $0 } }  // a new buffer on every call

    enum Descriptor: Equatable { case none, bytes, layout }

    static func prefetch<T>(_: T.Type, _ options: UInt32, priority: UInt32 = 0) -> Descriptor {
        guard let d = __AGPrefetchCompareValues(Metadata(T.self), ComparisonOptions(rawValue: options), priority) else { return .none }
        return UInt(bitPattern: d) == 1 ? .bytes : .layout
    }

    private struct ColdThenReady: Equatable { var a: [Int] }
    @Test func theFirstRequestIsColdThenTheLayoutIsReady() {  // arr pf3,pf3: nil, desc
        #expect(Self.prefetch(ColdThenReady.self, 0x3, priority: 7) == .none)
        #expect(Self.prefetch(ColdThenReady.self, 0x3) == .layout)
    }

    private struct Synchronous: Equatable { var a: [Int] }
    @Test func fetchingSynchronouslyReturnsTheLayoutAtOnce() {  // arr pf303, pf203: desc
        #expect(Self.prefetch(Synchronous.self, 0x303) == .layout)
    }

    private struct CopyOnWriteBit: Equatable { var a: [Int] }
    @Test func theCopyOnWriteBitIsNotPartOfTheEntry() {  // arr pf103,pf3: nil, desc
        #expect(Self.prefetch(CopyOnWriteBit.self, 0x103) == .none)
        #expect(Self.prefetch(CopyOnWriteBit.self, 0x3) == .layout)
    }

    private struct ModesApart: Equatable { var a: [Int] }
    @Test func eachModeHasItsOwnEntry() {  // arr pf3,pf2: nil, nil
        #expect(Self.prefetch(ModesApart.self, 0x3) == .none)
        #expect(Self.prefetch(ModesApart.self, 0x2) == .none)
    }

    private struct WarmsWrite: Equatable { var d: Double }
    @Test func aPrefetchWarmsAnInputWrite() {  // dbl pf3,w3: nil, ec=0/+
        _ = Self.prefetch(WarmsWrite.self, 0x3)
        let graph = Graph()
        let input = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: WarmsWrite(d: 0.0)) }
        let before = graph.version(of: input.id)
        graph.setValue(WarmsWrite(d: -0.0), for: input)
        #expect(graph.version(of: input.id) == before)
    }

    private struct WarmsCompare: Equatable { var d: Double }
    @Test func aPrefetchWarmsCompareValues() {  // dbl pf3,cv3: nil, eq
        _ = Self.prefetch(WarmsCompare.self, 0x3)
        #expect(compareValues(WarmsCompare(d: 0.0), WarmsCompare(d: -0.0), options: ComparisonOptions(rawValue: 0x3)))
    }

    private struct WarmsRule: Equatable { var a: [Int] }
    @Test func aPrefetchInModeTwoWarmsADefaultRule() {  // arr pf2,n2,r2: nil, ec=0
        _ = Self.prefetch(WarmsRule.self, 0x2)
        let f = Fixture { Attribute(Producer2(trigger: $0, make: { _ in WarmsRule(a: PrefetchCompareValuesTests.fresh(2)) })) }
        #expect(!f.step().changed)
    }

    private struct CompareWarmsPrefetch: Equatable { var a: [Int] }
    @Test func compareValuesWarmsAPrefetch() {  // arr cv3,pf3: ne, desc
        _ = compareValues(CompareWarmsPrefetch(a: Self.fresh(2)), CompareWarmsPrefetch(a: Self.fresh(2)), options: ComparisonOptions(rawValue: 0x3))
        #expect(Self.prefetch(CompareWarmsPrefetch.self, 0x3) == .layout)
    }

    private struct WriteWarmsPrefetch: Equatable { var a: [Int] }
    @Test func anInputWriteWarmsAPrefetch() {  // arr w3,pf3: ec=1, desc
        let graph = Graph()
        let input = graph.withCurrent(graph.makeSubgraph()) { Attribute(value: WriteWarmsPrefetch(a: Self.fresh(2))) }
        graph.setValue(WriteWarmsPrefetch(a: Self.fresh(2)), for: input)
        #expect(Self.prefetch(WriteWarmsPrefetch.self, 0x3) == .layout)
    }

    /// A low byte above 3 is an entry of its own, whose layout is not the bytes (arr and int `pf4,pf4`, `pf104,pf4`, `pf304`; measured
    /// apart, `LayoutCacheKey-2026-12-03/README.md`).
    private struct ModeFour: Equatable { var a: [Int] }
    @Test func aLowByteAboveThreeIsAnEntryOfItsOwn() {
        #expect(Self.prefetch(ModeFour.self, 0x104) == .none)
        #expect(Self.prefetch(ModeFour.self, 0x4) == .layout)
        #expect(Self.prefetch(ModeFour.self, 0x3) == .none)
        #expect(Self.prefetch(Int.self, 0x304) == .layout)
    }

    /// The descriptor of a ready layout, fetched synchronously (`out9/`, `out10/`: `pf300` … `pf303`).
    private struct PODPair { var a: Int; var b: Int }
    @Test func aPODIsBytesInModesZeroToTwoAndALayoutInModeThree() {  // int, dbl, raw
        for type in [Int.self, Double.self, PODPair.self] as [Any.Type] {
            #expect(descriptors(type) == [.bytes, .bytes, .bytes, .layout], "\(type)")
        }
    }

    @Test func aNonPODStructIsBytesInModesZeroAndOneAndALayoutAbove() {  // str, arr
        #expect(descriptors(String.self) == [.bytes, .bytes, .layout, .layout])
        #expect(descriptors([Int].self) == [.bytes, .bytes, .layout, .layout])
    }

    private final class Plain {}
    private final class EqualClass: Equatable { static func == (l: EqualClass, r: EqualClass) -> Bool { true } }
    @Test func aClassHasNoLayoutUnlessItIsEquatableInModesTwoAndThree() {  // ref, req
        #expect(descriptors(Plain.self) == [.none, .none, .none, .none])
        #expect(descriptors(EqualClass.self) == [.none, .none, .layout, .layout])
    }

    private struct Empty {}
    @Test func anEmptyTypeHasNoLayout() {  // emp
        #expect(descriptors(Empty.self) == [.none, .none, .none, .none])
    }

    @Test func anOptionalClassHasALayoutInEveryMode() {  // opr
        #expect(descriptors(Plain?.self) == [.layout, .layout, .layout, .layout])
    }

    private func descriptors(_ type: Any.Type) -> [Descriptor] {
        func open<T>(_: T.Type) -> [Descriptor] { (0...3).map { Self.prefetch(T.self, 0x300 | UInt32($0)) } }
        return _openExistential(type, do: open)
    }
}
