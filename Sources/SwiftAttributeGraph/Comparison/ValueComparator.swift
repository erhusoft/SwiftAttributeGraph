/// Resolves a ``ValuePolicy`` policy into a function for one value type. Called once per attribute, when it is created;
/// writing a value only calls the function that came out of here.
enum ValueComparator {
    /// The comparators already resolved by one graph, one per (value type, policy, cold mode), each in the ``NodeType`` that
    /// the nodes of that type and policy share. Resolving a type walks its layout,
    /// which costs far more than creating an attribute, so a graph does it once per type.
    struct Cache {
        private struct Key: Hashable {
            let type: ObjectIdentifier
            let policy: ValuePolicy
            let coldMode: ComparisonMode?
        }
        private var types: [Key: AnyObject] = [:]
        /// The last descriptor handed out and its key. Graphs create long runs of attributes of one type, and hashing
        /// the key on every creation was 4 % of the `fan-out` profile [O].
        private var lastKey: Key?
        private var lastType: AnyObject?

        /// The node descriptor of `Value` under `policy`, created on first use. Its first comparison asks the layout cache for the
        /// entry of `coldMode` (``ValueComparator/fetchLayoutOnFirstWrite(of:mode:then:)``); the policy `.comparison(.equatableAlways)`
        /// asks for mode 3 without being told. A native rule output passes its mode (``Graph/ruleOutputType(_:for:)``); the
        /// engine's own policies have no native counterpart and stay warm.
        mutating func nodeType<Value>(_ policy: ValuePolicy, coldMode: ComparisonMode? = nil, for type: Value.Type) -> NodeType<Value> {
            let key = Key(type: ObjectIdentifier(Value.self), policy: policy, coldMode: coldMode)
            if key == lastKey, let last = lastType { return unsafeDowncast(last, to: NodeType<Value>.self) }
            let found: AnyObject
            if let existing = types[key] {
                found = existing
            } else {
                let isEqual = ValueComparator.make(policy, for: Value.self)
                let type = NodeType(isEqual: isEqual, policy: policy)
                if let mode = coldMode ?? (policy == .comparison(.equatableAlways) ? .equatableAlways : nil) {
                    ValueComparator.fetchLayoutOnFirstWrite(of: type, mode: mode, then: isEqual)
                }
                // Native `Graph::intern_type` (15.8.3 `0x1b1a5428c`), for a type new to the graph and with `AG_PREFETCH_LAYOUTS` set, asks
                // for the layout of the value type in `flags & 3` with priority -1 (`0x1b1a54370`): the entry its first write asks for.
                // Only with the background queue; the engine's queue takes requests in order, so the priority has no counterpart.
                if ComparisonLayoutCache.buildsLayoutsInBackground && ComparisonLayoutCache.prefetchesLayoutsOnCreation,
                   let mode = type.nativeMode {
                    _ = ComparisonLayout.fetch(Value.self, lowByte: mode.rawValue, synchronously: false)
                }
                found = type
                types[key] = found
            }
            lastKey = key
            lastType = found
            return unsafeDowncast(found, to: NodeType<Value>.self)
        }
    }

    static func make<Value>(_ policy: ValuePolicy, for type: Value.Type) -> (Value, Value) -> Bool {
        switch policy {
        case .alwaysDifferent:
            return { _, _ in false }
        case .bits, .comparison(.bitwise):
            return { bitwiseEqual($0, $1) }
        case .comparison(.indirect):
            return ComparisonLayout.comparator(for: Value.self, mode: ComparisonMode.indirect.rawValue)
        case .comparison(.equatableUnlessPOD):
            if TypeLayout.isPOD(Value.self) { return planned(Value.self, mode: .view) }
            if let equal = equatableComparator(Value.self) { return equal }
            return ComparisonLayout.comparator(for: Value.self, mode: ComparisonMode.equatableUnlessPOD.rawValue)
        case .comparison(.equatableAlways):
            if let equal = equatableComparator(Value.self) { return equal }
            return ComparisonLayout.comparator(for: Value.self, mode: ComparisonMode.equatableAlways.rawValue)
        case .viewValue:
            return planned(Value.self, mode: .view)
        case .stateWrite:
            return planned(Value.self, mode: .state)
        case .environment:
            let byState = planned(Value.self, mode: .state)
            return { bitwiseEqual($0, $1) || byState($0, $1) }
        }
    }

    /// Modes 1, 2 and 3 as native `value_set_internal` (`0x1b1a54bb4`) and `_AGGraphSetOutputValue` (`0x1b1a6e26c`) apply them to a
    /// stored value: the comparison needs the type's layout descriptor in `mode`, and the first request of the entry (type, mode) in the
    /// process misses. `TypeDescriptorCache::fetch` (`0x1b1a62c90`) then records
    /// the type as pending, queues its construction on a background queue (`drain_queue`, `0x1b1a64164`) and returns no descriptor,
    /// so `LayoutDescriptor::compare` (`0x1b1a60dfc`) compares the bytes; once the descriptor is published, mode 3 uses `==` or the
    /// layout (``ComparisonLayout``). The miss builds the layout too, as the background queue would, so its fields' entries are warm.
    /// Native publishes it whenever the background queue runs; the engine publishes it right after the miss, the earliest native can,
    /// so only the write that misses compares bytes (``ComparisonLayoutCache``; `ColdLayoutWriteTests`, `ModeTwoColdLayoutTests`).
    ///
    /// The node type's first comparison asks the cache and then puts `isEqual` in its place, as native keeps the descriptor in the
    /// attribute type (`+0x30`) and does not ask again: later writes call `isEqual` directly, with no check. A comparison that
    /// stayed in place to test a flag cost about 7 ns on every write in Release (34 → 41 ns for an equal `Double`) [O].
    ///
    /// The write that misses leaves ``NodeType/layoutPending`` set until the next comparison, so the edges of readers of offsets compared
    /// in that write compare bytes, as native's still find no layout (`OffsetEdgeComparisonTests`).
    static func fetchLayoutOnFirstWrite<Value>(of type: NodeType<Value>, mode: ComparisonMode,
                                               then isEqual: @escaping (Value, Value) -> Bool) {
        type.isEqual = { [unowned type] left, right in
            guard case .ready = ComparisonLayout.fetch(Value.self, lowByte: mode.rawValue, synchronously: false) else {
                type.layoutPending = true
                // With the background queue every write asks again until the layout is published; otherwise the next one uses it.
                if !ComparisonLayoutCache.buildsLayoutsInBackground {
                    type.isEqual = { [unowned type] left, right in
                        type.layoutPending = false
                        type.isEqual = isEqual
                        return isEqual(left, right)
                    }
                }
                return bitwiseEqual(left, right)
            }
            type.layoutPending = false
            type.isEqual = isEqual
            return isEqual(left, right)
        }
    }

    private static func planned<Value>(_: Value.Type, mode: ComparisonPlan.Mode) -> (Value, Value) -> Bool {
        let size = MemoryLayout<Value>.size
        if size == 0 { return { _, _ in true } }
        let plan = ComparisonPlan.make(for: Value.self, mode: mode)
        if plan.operationCount == 1, case let .bytes(offset, count) = plan.operations[0], offset == 0, count == size {
            return { bitwiseEqual($0, $1) }                      // the whole value is bytes: the fast path of M0
        }
        return { left, right in
            withUnsafeBytes(of: left) { l in
                withUnsafeBytes(of: right) { r in plan.equal(l.baseAddress!, r.baseAddress!) }
            }
        }
    }

    /// `==` of `Value` if it is `Equatable`; `nil` otherwise.
    private static func equatableComparator<Value>(_: Value.Type) -> ((Value, Value) -> Bool)? {
        guard let type = Value.self as? any Equatable.Type else { return nil }
        func open<E: Equatable>(_: E.Type) -> (Value, Value) -> Bool {
            { left, right in
                withUnsafePointer(to: left) { l in
                    withUnsafePointer(to: right) { r in
                        UnsafeRawPointer(l).assumingMemoryBound(to: E.self).pointee
                            == UnsafeRawPointer(r).assumingMemoryBound(to: E.self).pointee
                    }
                }
            }
        }
        return open(type)
    }
}
