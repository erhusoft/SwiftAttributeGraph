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
        /// asks for mode 3 without being told. A native rule output in mode 2 passes it (``Graph/ruleOutputType(_:for:)``); the
        /// engine's own policies have no native counterpart and stay warm.
        mutating func nodeType<Value>(_ policy: ValuePolicy, coldMode: ComparisonMode? = nil, for type: Value.Type) -> NodeType<Value> {
            let key = Key(type: ObjectIdentifier(Value.self), policy: policy, coldMode: coldMode)
            if key == lastKey, let last = lastType { return unsafeDowncast(last, to: NodeType<Value>.self) }
            let found: AnyObject
            if let existing = types[key] {
                found = existing
            } else {
                let isEqual = ValueComparator.make(policy, for: Value.self)
                let type = NodeType(isEqual: isEqual)
                if let mode = coldMode ?? (policy == .comparison(.equatableAlways) ? .equatableAlways : nil) {
                    ValueComparator.fetchLayoutOnFirstWrite(of: type, mode: mode, then: isEqual)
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
        case .bits, .comparison(.bitwise), .comparison(.indirect):
            return { bitwiseEqual($0, $1) }
        case .comparison(.equatableUnlessPOD):
            if TypeLayout.isPOD(Value.self) { return planned(Value.self, mode: .view) }
            if let equal = equatableComparator(Value.self) { return equal }
            return { bitwiseEqual($0, $1) }
        case .comparison(.equatableAlways):
            if let equal = equatableComparator(Value.self) { return equal }
            return { bitwiseEqual($0, $1) }
        case .viewValue:
            return planned(Value.self, mode: .view)
        case .stateWrite:
            return planned(Value.self, mode: .state)
        case .environment:
            let byState = planned(Value.self, mode: .state)
            return { bitwiseEqual($0, $1) || byState($0, $1) }
        }
    }

    /// Modes 2 and 3 as native `value_set_internal` (`0x1b1a54bb4`) and `_AGGraphSetOutputValue` (`0x1b1a6e26c`) apply them to a
    /// stored value: the comparison needs the type's layout descriptor in `mode`, and the first request of the entry (type, mode) in the
    /// process misses. `TypeDescriptorCache::fetch` (`0x1b1a62c90`) then records
    /// the type as pending, queues its construction on a background queue (`drain_queue`, `0x1b1a64164`) and returns no descriptor,
    /// so `LayoutDescriptor::compare` (`0x1b1a60dfc`) compares the bytes; once the descriptor is published, mode 3 uses `==`.
    /// Native publishes it whenever the background queue runs; the engine publishes it right after the miss, the earliest native can,
    /// so only the write that misses compares bytes (``ComparisonLayoutCache``; `ColdLayoutWriteTests`, `ModeTwoColdLayoutTests`).
    ///
    /// The node type's first comparison asks the cache and then puts `isEqual` in its place, as native keeps the descriptor in the
    /// attribute type (`+0x30`) and does not ask again: later writes call `isEqual` directly, with no check. A comparison that
    /// stayed in place to test a flag cost about 7 ns on every write in Release (34 → 41 ns for an equal `Double`) [O].
    static func fetchLayoutOnFirstWrite<Value>(of type: NodeType<Value>, mode: ComparisonMode,
                                               then isEqual: @escaping (Value, Value) -> Bool) {
        type.isEqual = { [unowned type] left, right in
            type.isEqual = isEqual
            if ComparisonLayoutCache.shared.fetch(Value.self, mode: mode, synchronously: false) { return isEqual(left, right) }
            return bitwiseEqual(left, right)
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
