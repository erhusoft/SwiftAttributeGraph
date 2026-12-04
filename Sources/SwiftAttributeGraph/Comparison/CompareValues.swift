/// Compares two values with a comparison mode (`compareValues(_:_:mode:)` in native AttributeGraph; default `.equatableAlways`).
/// Native turns the mode into options with the copy-on-write bit (`0x100 | mode`, measured with LLDB on macOS 15.8.3), so this is
/// `compareValues(_:_:options:)` with those options: the first call for a type and mode in the process compares bytes.
/// Known difference: for a struct holding a `String` with its own partial `==`, native `.equatableAlways` compares by bytes and this
/// function uses the `==`.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, mode: ComparisonMode = .equatableAlways) -> Bool {
    compareValues(lhs, rhs, options: ComparisonOptions(mode: mode))
}

/// Compares two values with the mode in the low byte of `options` (`compareValues(_:_:options:)` in native AttributeGraph).
///
/// Native's Swift function adds the copy-on-write bit before calling `_AGCompareValues` (`orr w3, w8, #0x100` at `0x1b1a79230`;
/// LLDB: `options: 3` arrives as `0x103`), so the bit changes nothing here. `_AGCompareValues` asks `LayoutDescriptor::fetch` for the
/// type's layout in that mode; the first request of the entry (type, mode) in the process misses and compares bytes,
/// and every later one uses the layout (`TypeDescriptorCache::fetch`, `0x1b1a62c90`). In mode 3 the entry is the one an
/// `Attribute(value:)` write uses, and in mode 2 the one of a rule with the default `comparisonMode`: either warms the other
/// (`Results/LayoutCacheKey-2026-12-03`, cells `cv3,cv3`, `cv3,w3`, `cm3,w3`, `w3,cv103,cv3,cm3`, `cv102,cv102`, `cv102,n2,r2`,
/// `n2,r2,cv102`; `CompareValuesLayoutTests`, `ModeTwoColdLayoutTests`). With `fetchLayoutsSynchronously` the layout is built at
/// once. The layout is ``ComparisonLayout``'s: `==` for an `Equatable` type at the mode's threshold, otherwise the shape of the type,
/// whose indirect payloads and dynamic types are fetched with the same options (`FieldLayoutComparisonTests`; mode 1:
/// `Results/FieldLayout-2026-12-03`, `c-S30m1`). A low byte above 3 is compared bitwise.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, options: ComparisonOptions) -> Bool {
    guard let mode = options.mode else { return bitwiseEqual(lhs, rhs) }
    let synchronously = options.contains(.fetchLayoutsSynchronously)
    guard case let .ready(layout) = ComparisonLayout.fetch(Value.self, lowByte: mode.rawValue, synchronously: synchronously) else {
        return bitwiseEqual(lhs, rhs)
    }
    return withUnsafePointer(to: lhs) { l in
        withUnsafePointer(to: rhs) { r in
            ComparisonLayout.equal(layout, count: MemoryLayout<Value>.size, UnsafeRawPointer(l), UnsafeRawPointer(r),
                                   mode: mode.rawValue, synchronously: synchronously)
        }
    }
}
