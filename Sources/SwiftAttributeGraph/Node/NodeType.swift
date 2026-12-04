/// What all the nodes of one value type and comparison policy share inside a graph: the comparison and, once a closure
/// rule of the type has been created, the function that runs one. Each graph resolves it once per (type, policy) in
/// `ValueComparator.Cache` and every node keeps a reference to it.
///
/// It plays the part of the per-type attribute descriptor of native AttributeGraph [?]: the node stays small and the
/// typed work lives in functions specialized for `Value`.
@usableFromInline final class NodeType<Value> {
    /// Whether two values count as the same under the policy. Mode 3 starts with a comparison that runs once and then
    /// replaces itself (``ValueComparator/Cache``), so it is a variable; the graph is used from one thread.
    #if DEBUG && !SAG_UNCHECKED
    @usableFromInline var isEqual: (Value, Value) -> Bool
    #else
    @exclusivity(unchecked) @usableFromInline var isEqual: (Value, Value) -> Bool
    #endif

    /// Runs a ``ClosureRuleNode`` of this type (given as its base class) and stores its result; returns whether the
    /// value changed. `nil` until the first closure rule of the type is created.
    ///
    /// The type does not name `Value`: an optional function whose type depends on `Value` made the unspecialized
    /// `ClosureRuleNode.evaluate` ask the runtime for its metadata on every run [O].
    ///
    /// It is set by `Graph.makeRule` (closure form), which is `@inlinable`: the function is compiled in the caller's
    /// specialization, so a run neither asks the runtime for the metadata of `Optional<Value>` nor copies the value
    /// through value witnesses [O]. Every function stored here does the same thing, so which caller sets it does not
    /// matter. The graph is used from one thread, so the lazy write is not a race.
    #if DEBUG && !SAG_UNCHECKED
    @usableFromInline var runClosureRule: ((NodeBox) -> Bool)?
    #else
    @exclusivity(unchecked) @usableFromInline var runClosureRule: ((NodeBox) -> Bool)?
    #endif

    /// The comparison mode of the attribute type in native AttributeGraph (its `flags & 3`), which the edge of a reader of an offset of
    /// the value compares in (``rangeEqual(_:_:offset:size:)``); `nil` for the engine's own policies, which compare such edges by bytes.
    let nativeMode: ComparisonMode?

    /// The policy the type was resolved from.
    let policy: ValuePolicy

    /// Set by the write that missed the layout of `Value` in the cache (``ValueComparator/fetchLayoutOnFirstWrite(of:mode:then:)``)
    /// until the next comparison: native publishes the layout from a background queue, so the edges compared in that same write find
    /// none yet and compare bytes (`mixedCold`, `ruleSource`).
    var layoutPending = false

    /// The layout the edges compare with once it was found ready, as native keeps it in the attribute type (`+0x30`).
    private var edgeLayout: ComparisonLayout.Layout?
    private var edgeLayoutFound = false

    init(isEqual: @escaping (Value, Value) -> Bool, policy: ValuePolicy) {
        self.isEqual = isEqual
        self.policy = policy
        nativeMode = if case let .comparison(mode) = policy { mode } else { nil }
    }

    /// Whether the bytes `[offset, offset + size)` of two values count as equal for the edge of a reader of an offset attribute, as native
    /// `compare_edge_values` (15.7.9 C `0x18a8857a4`) judges it when the value of the source changes: a range of size 0 is equal; the
    /// whole value from 0 counts as changed; otherwise ``ComparisonLayout/equalPartially(_:_:_:offset:size:mode:)`` with the layout of
    /// `Value` in the attribute type's mode, fetched without waiting (options `mode | 0x100`), and the bytes while there is none.
    func rangeEqual(_ old: Value, _ new: Value, offset: Int, size: Int) -> Bool {
        if size == 0 { return true }
        let full = MemoryLayout<Value>.size
        if (offset == 0 && size == full) || offset + size > full { return false }
        var layout: ComparisonLayout.Layout? = nil
        if let mode = nativeMode?.rawValue {
            if !edgeLayoutFound && (!layoutPending || ComparisonLayoutCache.buildsLayoutsInBackground),
               case let .ready(found) = ComparisonLayout.fetch(Value.self, lowByte: mode, synchronously: false) {
                edgeLayout = found
                edgeLayoutFound = true
            }
            if edgeLayoutFound { layout = edgeLayout }
        }
        return withUnsafePointer(to: old) { l in
            withUnsafePointer(to: new) { r in
                ComparisonLayout.equalPartially(layout, UnsafeRawPointer(l), UnsafeRawPointer(r), offset: offset, size: size,
                                                mode: nativeMode?.rawValue ?? 0)
            }
        }
    }
}
