/// Compares two values with a comparison mode (`compareValues(_:_:mode:)` in native AttributeGraph; default `.equatableAlways`).
/// Native turns the mode into options with the copy-on-write bit (`0x100 | mode`, measured with LLDB on macOS 15.8.3), so this is
/// `compareValues(_:_:options:)` with those options: in modes 2 and 3 the first call for a type in the process compares bytes.
/// Known difference: for a struct holding a `String` with its own partial `==`, native `.equatableAlways` compares by bytes and this
/// function uses the `==`.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, mode: ComparisonMode = .equatableAlways) -> Bool {
    compareValues(lhs, rhs, options: ComparisonOptions(mode: mode))
}

/// Compares two values with the mode in the low byte of `options` (`compareValues(_:_:options:)` in native AttributeGraph).
///
/// Native's Swift function adds the copy-on-write bit before calling `_AGCompareValues` (`orr w3, w8, #0x100` at `0x1b1a79230`;
/// LLDB: `options: 3` arrives as `0x103`), so the bit changes nothing here. `_AGCompareValues` asks `LayoutDescriptor::fetch` for the
/// type's layout in that mode; in modes 2 and 3 the first request of the entry (type, mode) in the process misses and compares bytes,
/// and every later one uses the layout (`TypeDescriptorCache::fetch`, `0x1b1a62c90`). In mode 3 the entry is the one an
/// `Attribute(value:)` write uses, and in mode 2 the one of a rule with the default `comparisonMode`: either warms the other
/// (`Results/LayoutCacheKey-2026-12-03`, cells `cv3,cv3`, `cv3,w3`, `cm3,w3`, `w3,cv103,cv3,cm3`, `cv102,cv102`, `cv102,n2,r2`,
/// `n2,r2,cv102`; `CompareValuesLayoutTests`, `ModeTwoColdLayoutTests`). With `fetchLayoutsSynchronously` the layout is built at
/// once. Modes 0 and 1 compare bytes. A value without a mode the engine models is compared bitwise.
public func compareValues<Value>(_ lhs: Value, _ rhs: Value, options: ComparisonOptions) -> Bool {
    let mode = options.mode ?? .bitwise
    if mode == .equatableAlways || mode == .equatableUnlessPOD,
       !ComparisonLayoutCache.shared.fetch(Value.self, mode: mode, synchronously: options.contains(.fetchLayoutsSynchronously)) {
        return bitwiseEqual(lhs, rhs)
    }
    return ValueComparator.make(.comparison(mode), for: Value.self)(lhs, rhs)
}
