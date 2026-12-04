import Testing
@testable import SwiftAttributeGraph

/// `compareValues(_:_:mode:)` and `compareValues(_:_:options:)` (native `compareValues`, Swift interface). Checked against the
/// warm matrix measured on macOS 15.8. The earlier "difference" for a struct holding a `String` with a partial `==` was the
/// cold first call; warm, Apple gives true, like this engine. In modes 2 and 3 the first call for a type in the process compares
/// bytes, whatever the copy-on-write bit (native always adds it), so the warm cases warm their types first
/// (`CompareValuesLayoutTests`, `ModeTwoColdLayoutTests`).
@Suite struct CompareValuesTests {
    /// Builds the layout of `V` in `mode` at once (`fetchLayoutsSynchronously`), as native's after its background queue ran.
    private func warm<V>(_ value: V, mode: UInt32 = 3) { _ = compareValues(value, value, options: ComparisonOptions(rawValue: 0x300 | mode)) }

    private struct PODPartialEq: Equatable {
        var a: Int64; var b: Int64
        static func == (l: PODPartialEq, r: PODPartialEq) -> Bool { l.a == r.a }
    }
    private struct StringSynth: Equatable { var s: String }
    private final class ClassEq: Equatable {
        let v: Int; init(_ v: Int) { self.v = v }
        static func == (l: ClassEq, r: ClassEq) -> Bool { true }
    }

    private final class ColdToken {}
    private struct ColdLayoutValue: Equatable {
        let token: ColdToken
        let value: Int
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }
    }
    private struct SynchronousColdLayoutValue: Equatable {
        let token: ColdToken
        let value: Int
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }
    }
    private struct ColdPODValue: Equatable {
        var id: Int64
        var extra: Int64
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }
    private struct SynchronousColdPODValue: Equatable {
        var id: Int64
        var extra: Int64
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    @Test func bitwiseComparesBytes() {
        #expect(compareValues(0.0, -0.0, mode: .bitwise) == false)
        #expect(compareValues(String(repeating: "a", count: 40), String(repeating: "a", count: 40), mode: .bitwise) == false)
    }

    @Test func equatableUnlessPODUsesBytesForPODAndEqualityForStrings() {
        warm(PODPartialEq(a: 1, b: 2), mode: 2)
        warm(StringSynth(s: ""), mode: 2)
        #expect(compareValues(PODPartialEq(a: 1, b: 2), PODPartialEq(a: 1, b: 3), mode: .equatableUnlessPOD) == false)
        #expect(compareValues(StringSynth(s: String(repeating: "b", count: 40)), StringSynth(s: String(repeating: "b", count: 40)), mode: .equatableUnlessPOD) == true)
    }

    @Test func equatableAlwaysUsesEqualityForPODAndSynthesizedStrings() {
        warm(PODPartialEq(a: 1, b: 2))
        warm(StringSynth(s: ""))
        warm(ClassEq(0))
        #expect(compareValues(PODPartialEq(a: 1, b: 2), PODPartialEq(a: 1, b: 3), mode: .equatableAlways) == true)
        #expect(compareValues(StringSynth(s: String(repeating: "b", count: 40)), StringSynth(s: String(repeating: "b", count: 40)), mode: .equatableAlways) == true)
        #expect(compareValues(ClassEq(1), ClassEq(2), mode: .equatableAlways) == true)
    }

    @Test func defaultModeIsEquatableAlways() {
        warm(PODPartialEq(a: 1, b: 2))
        #expect(compareValues(PODPartialEq(a: 1, b: 2), PODPartialEq(a: 1, b: 3)) == true)
    }

    private struct CopyOnWriteProbe: Equatable {
        var a: Int64; var b: Int64
        static func == (l: Self, r: Self) -> Bool { l.a == r.a }
    }
    @Test func theCopyOnWriteBitDoesNotChangeModeThree() {
        // Measured on macOS 15.8.3 (`LayoutCacheKey-2026-12-03/probe-existing`, Debug and Release, 5 of 5 fresh processes): 0x003
        // compares bytes (false) only on the first call of the type, while its layout is cold, and with == (true) afterwards; after a
        // 0x103 call it is true at once. The earlier reading (0x003 bytes, 0x103 ==) was that first call. Mode 2 stays bytes for a POD.
        let x = CopyOnWriteProbe(a: 1, b: 2), y = CopyOnWriteProbe(a: 1, b: 3)
        #expect(compareValues(x, y, options: ComparisonOptions(rawValue: 0x003)) == false)
        #expect(compareValues(x, y, options: ComparisonOptions(rawValue: 0x003)) == true)
        #expect(compareValues(x, y, options: ComparisonOptions(rawValue: 0x103)) == true)
        #expect(compareValues(x, y, options: ComparisonOptions(rawValue: 0x002)) == false)
    }

    @Test func optionsSelectTheMode() {
        #expect(compareValues(0.0, -0.0, options: ComparisonOptions(rawValue: 0x303)) == true)
        #expect(compareValues(0.0, -0.0, options: ComparisonOptions(rawValue: 0x103)) == true)
        #expect(compareValues(0.0, -0.0, options: ComparisonOptions(rawValue: 0x100)) == false)
    }

    @Test func stateComparisonFallsBackToBytesUntilLayoutIsReady() {
        let lhs = ColdLayoutValue(token: ColdToken(), value: 1)
        let rhs = ColdLayoutValue(token: ColdToken(), value: 1)
        let options = ComparisonOptions(rawValue: 0x103)

        #expect(compareValues(lhs, rhs, options: options) == false)
        #expect(compareValues(lhs, rhs, options: options) == true)
    }

    @Test func synchronousLayoutFetchSkipsTheColdByteFallback() {
        let lhs = SynchronousColdLayoutValue(token: ColdToken(), value: 1)
        let rhs = SynchronousColdLayoutValue(token: ColdToken(), value: 1)
        let options = ComparisonOptions(rawValue: 0x303)

        #expect(compareValues(lhs, rhs, options: options) == true)
    }

    @Test func podComparisonFallsBackToBytesUntilLayoutIsReady() {
        let options = ComparisonOptions(rawValue: 0x103)

        #expect(compareValues(ColdPODValue(id: 1, extra: 100), ColdPODValue(id: 1, extra: 200), options: options) == false)
        #expect(compareValues(ColdPODValue(id: 1, extra: 200), ColdPODValue(id: 1, extra: 300), options: options) == true)
    }

    @Test func synchronousLayoutFetchSkipsTheColdByteFallbackForPOD() {
        let options = ComparisonOptions(rawValue: 0x303)

        #expect(compareValues(SynchronousColdPODValue(id: 1, extra: 100), SynchronousColdPODValue(id: 1, extra: 200), options: options) == true)
    }
}
