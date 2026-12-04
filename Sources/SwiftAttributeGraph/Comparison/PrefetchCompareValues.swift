/// Asks for the comparison layout of `type` in the mode in the low byte of `options`, and returns it if it is ready
/// (`AGPrefetchCompareValues`, imported in native AttributeGraph as `__AGPrefetchCompareValues(_:_:_:)`).
///
/// Native (`0x1b1a51da0`) is `LayoutDescriptor::fetch` on heap mode 0. It asks `TypeDescriptorCache::fetch` (`0x1b1a62c90`) for the
/// entry (type, `options & 0xff`): the one that `compareValues`, an `Attribute(value:)` write and a native rule's output use, so each
/// warms the others. The copy-on-write bit is not part of the entry. On a miss with asynchronous layouts native records the entry as
/// pending, queues its construction by `priority` and returns null; with `fetchLayoutsSynchronously` (`0x200`), or with
/// `AG_ASYNC_LAYOUTS=0`, it builds the layout at once and returns it. The engine publishes a layout right after the miss, so the next
/// request finds it ready, and `priority`, which only orders native's queue, changes nothing.
///
/// The pointer is opaque: native returns its layout program, which the engine does not have, so only whether it is null and whether it
/// is `1` (the layout is the bytes of the value) are modeled (``PrefetchedLayout``). A low byte above 3 is an entry of its own, cold
/// once and then a layout, as mode 3 (measured for `Int` and `[Int]`).
///
/// Measured on macOS 15.8.3 in `tools/GraphContinuationProbe/Results/LayoutCacheKey-2026-12-03` (`out9/`, `out10/`;
/// `PrefetchCompareValuesTests`).
public func __AGPrefetchCompareValues(_ type: Metadata, _ options: ComparisonOptions, _ priority: UInt32) -> UnsafePointer<UInt8>? {
    let lowByte = UInt8(truncatingIfNeeded: options.rawValue)
    guard ComparisonLayoutCache.shared.fetch(type.type, lowByte: lowByte, synchronously: options.contains(.fetchLayoutsSynchronously)) else {
        return nil
    }
    return PrefetchedLayout.descriptor(of: type.type, mode: options.mode ?? .equatableAlways)
}

/// What native's ready layout descriptor is for a type and a mode, as far as it can be seen from outside: null, `1` (compare the bytes)
/// or a layout program. Measured with `AGPrefetchCompareValues` and options `0x300 | mode` on macOS 15.8.3 (`out9/`, `out10/`):
/// - a type of size 0 has none (an empty struct);
/// - a class has none in modes 0 and 1, and in modes 2 and 3 a layout if it is `Equatable` and none if it is not;
/// - an `Optional` has a layout in every mode (measured for an optional class);
/// - any other type is the bytes in modes 0 and 1, in mode 2 the bytes if it is POD and a layout if not, and a layout in mode 3, POD
///   included (`Int`, `Double`, a POD struct without `==`, `String`, `[Int]`).
///
/// Not measured: enums other than `Optional`, an `Optional` of a non-class, tuples, functions, existentials and metatypes; they follow
/// the last rule.
enum PrefetchedLayout {
    nonisolated(unsafe) static let bytes = UnsafePointer<UInt8>(bitPattern: 1)!

    /// A stable pointer that stands for a layout program; it must not be read.
    nonisolated(unsafe) static let program: UnsafePointer<UInt8> = {
        let storage = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        storage.initialize(to: 0)
        return UnsafePointer(storage)
    }()

    static func descriptor(of type: Any.Type, mode: ComparisonMode) -> UnsafePointer<UInt8>? {
        func size<T>(_: T.Type) -> Int { MemoryLayout<T>.size }
        if _openExistential(type, do: size) == 0 { return nil }
        switch TypeLayout.kind(of: type) {
        case .reference:
            guard mode == .equatableUnlessPOD || mode == .equatableAlways, type is any Equatable.Type else { return nil }
            return program
        case .optional:
            return program
        default:
            switch mode {
            case .bitwise, .indirect: return bytes
            case .equatableUnlessPOD: return TypeLayout.isPOD(type) ? bytes : program
            case .equatableAlways: return program
            }
        }
    }
}
