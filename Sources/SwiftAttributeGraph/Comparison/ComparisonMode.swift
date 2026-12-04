/// The comparison modes of native AttributeGraph (`AGComparisonMode`, the `mode:` of `compareValues`). The engine uses
/// them through ``ValuePolicy/comparison(_:)``.
public enum ComparisonMode: UInt8, Hashable, Sendable {
    /// Compares the bytes of the value (`AGComparisonModeBitwise`, raw 0). Measured with `compare-mode`.
    case bitwise = 0
    /// Compares by the shape of the type (`AGComparisonModeIndirect`, raw 1): like `bitwise`, except that the values held by an
    /// opaque existential and the payloads of `indirect` enum cases are compared by their bytes (or as their type would be in mode 1)
    /// instead of the box pointers (``ComparisonLayout``; `FieldLayoutComparisonTests`).
    case indirect = 1
/// Corresponds to `AGComparisonMode` 2 (EquatableUnlessPOD) in its warm state, i.e. with the type layouts already
/// built (measured on macOS 15.8.3 with options `0x302`). A trivial (POD) type is compared by its bytes, so an
/// `==` of its own is ignored, `Double.nan` equals itself and `0.0` differs from `-0.0`. A non-trivial `Equatable`
/// type uses its `==`. A non-trivial type that is not `Equatable` is compared by the shape of its type (``ComparisonLayout``): a
/// struct field by field, each as its own type would be, an enum by its tag and payload, an existential as its dynamic type; a class
/// without `==` and a closure by their bytes, that is, by identity.
///
/// Cold, with asynchronous layouts, the first request of the entry (type, 2) in the process compares bytes. `compareValues` and a
/// rule that keeps the default `comparisonMode` reproduce it (`ModeTwoColdLayoutTests`); the engine's own
/// `.comparison(.equatableUnlessPOD)` policy has no native counterpart and stays warm.
case equatableUnlessPOD
/// Corresponds to `AGComparisonMode` 3 (EquatableAlways, options `0x103`), measured on macOS 15.7.9 with the
/// `compare-values-103-102` scenario. An `Equatable` type is compared with its `==`, POD included (so `Double.nan`
/// differs from itself and `0.0` equals `-0.0`). A type that is not `Equatable` is compared by the shape of its type, as in
/// ``equatableUnlessPOD`` with this mode for each part (``ComparisonLayout``). It differs from ``equatableUnlessPOD`` only for POD
/// types and the POD parts of a type.
case equatableAlways
}
