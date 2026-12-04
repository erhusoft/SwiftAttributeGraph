/// How the engine decides whether a new value of an attribute counts as a change.
///
/// SwiftUI does not compare with one function. The measured rules (macOS 15.7.9, steady state; see
/// `docs/DISENO-M2.md` §2) are resolved once, when the attribute is created, from the type of its value:
public enum ValuePolicy: Hashable, Sendable {
    /// The properties of a view, and the default. A trivial value is compared by its bytes (an `==` of its own is
    /// ignored); otherwise each field by its own rule: `Equatable` fields with `==`, references by identity.
    case viewValue
    /// An environment value: equal if the bytes are equal or if the `@State` rule says equal.
    case environment
    /// A `@State` write: `Equatable` values (and the `Equatable` fields of the rest, trivial ones included) with `==`;
    /// references by identity.
    case stateWrite
    /// Every new value counts as a change.
    case alwaysDifferent
    /// Only the bytes of the value (references by identity), without looking at the type: the policy of M0. A safe
    /// floor: it can run a rule that SwiftUI would skip, never skip one that SwiftUI would run.
    case bits
    /// One of the comparison modes of native AttributeGraph (``ComparisonMode``).
    case comparison(ComparisonMode)
}

extension ValuePolicy {
    /// The policy of the output of a rule whose body declares `mode` (`_AttributeBody.comparisonMode`). Native keeps the mode in the
    /// attribute type's flags, and `_AGGraphSetOutputValue` (`0x1b1a6e26c`) compares each new output with options
    /// `0x80000100 | flags & 3`. Measured on macOS 15.8.3 (`Results/LayoutCacheKey-2026-12-03/out4`, `RuleComparisonModeTests`):
    /// - mode 3 compares the first output of the type in the process by its bytes and later ones with `==`, sharing the layout entry
    ///   of inputs and `compareValues` (``ValueComparator`` installs the cold first request for `.comparison(.equatableAlways)`);
    /// - mode 2, the default, has its own entry and cold first request (`ModeTwoColdLayoutTests`);
    /// - modes 0 and 1 compare bytes for a rebuilt array, so it always changes; mode 1 compares what an existential or an `indirect`
    ///   case holds, and also has a cold first request (`FieldLayoutComparisonTests`).
    public static func ruleOutput(_ mode: ComparisonMode) -> ValuePolicy {
        .comparison(mode)
    }
}

/// Compares the bytes of two values of the same type, eight at a time.
///
/// Padding bytes (and the unused words of an existential) are not guaranteed to be equal for equal values, so this
/// can report "changed" when nothing changed. That is on the safe side: a rule runs once more, never once less. The
/// policies other than `.bits` use a ``ComparisonPlan``, which never reads padding.
@inline(__always)
func bitwiseEqual<Value>(_ a: Value, _ b: Value) -> Bool {
    withUnsafeBytes(of: a) { left in
        withUnsafeBytes(of: b) { right in
            let count = left.count
            var offset = 0
            while offset + 8 <= count {
                if left.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    != right.loadUnaligned(fromByteOffset: offset, as: UInt64.self) { return false }
                offset += 8
            }
            while offset < count {
                if left[offset] != right[offset] { return false }
                offset += 1
            }
            return true
        }
    }
}

/// Whether two ranges of memory hold the same bytes.
@inline(__always)
func bytesEqual(_ left: UnsafeRawPointer, _ right: UnsafeRawPointer, _ count: Int) -> Bool {
    var offset = 0
    while offset + 8 <= count {
        if left.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            != right.loadUnaligned(fromByteOffset: offset, as: UInt64.self) { return false }
        offset += 8
    }
    while offset < count {
        if left.load(fromByteOffset: offset, as: UInt8.self) != right.load(fromByteOffset: offset, as: UInt8.self) { return false }
        offset += 1
    }
    return true
}
