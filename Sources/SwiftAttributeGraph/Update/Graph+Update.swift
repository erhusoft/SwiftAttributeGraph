/// One entry of the update stack: a node being brought up to date and the next input edge to verify.
///
/// Resuming at `next` instead of rescanning the inputs is the update-stack idea of Compute (`UpdateStack`).
/// Packed to 16 bytes so 8 frames fit in one 128-byte Apple Silicon L1 cache line (4 in a 64-byte x86_64 line).
struct UpdateFrame {
    var node: UInt32
    /// A nonnegative input cursor, or `-1` while a resumable rule is suspended.
    var next: Int32
    /// Source node requested while suspended on a resumable rule; no source is freed while an update is active.
    var waiting: UInt32 = Graph.noNode
    /// Remembers whether an earlier input edge already had a changed version when the frame leaves to update a later
    /// dirty input edge.
    var inputChanged = false
    /// Cooperative cancellation flag set by `Graph.cancelUpdate()`.
    var isCancelled = false
}

extension Graph {
    // MARK: Cancellation

    /// Cooperatively marks all active frames on the current update stack as cancelled.
    public func cancelUpdate() {
        assertOwnThread()
        precondition(!frames.isEmpty, "cancelUpdate: no update is currently running")
        for index in frames.indices {
            if frames[index].isCancelled { continue }
            frames[index].isCancelled = true
        }
    }

    /// Whether the current update frame has been marked cancelled via ``cancelUpdate()``.
    public var updateWasCancelled: Bool {
        assertOwnThread()
        precondition(!frames.isEmpty, "updateWasCancelled: no update is currently running")
        return frames[frames.count - 1].isCancelled
    }

    @inline(__always)
    var isCurrentFrameCancelled: Bool {
        !frames.isEmpty && frames[frames.count - 1].isCancelled
    }

    /// Whether any input of the currently evaluating rule changed, excluding `excluded`.
    public func anyInputsChanged(excluding excluded: [AnyAttribute] = []) -> Bool {
        precondition(evaluatingNode != Graph.noNode, "no attribute updating")
        return anyInputChanged(of: evaluatingNode, excluding: excluded.map { $0.id.index })
    }

    // MARK: Reading

    /// The value of an attribute, bringing it up to date first if it is dirty.
    ///
    /// Inside a rule the read is recorded as a dependency of that rule.
    ///
    /// The generic part is inlined into the caller so it is specialized for `Value`: the rest of the read is the
    /// non-generic ``beginRead(_:unprefetched:)`` (see there for why).
    @inlinable
    public func value<Value>(of attribute: Attribute<Value>) -> Value {
        guard let box = beginRead(attribute.id) else { return readIndirect(attribute) }
        return finishRead(box, as: Value.self)
    }

    /// Everything ``value(of:)`` does before taking the value out of the node, for a node that is not indirect:
    /// returns its box, or `nil` (having done nothing) when the attribute is indirect.
    ///
    /// A fully generic `value(of:)` compiled once in this module paid, on every read, for instantiating the metadata of
    /// `TypedNode<Value>` and `Optional<Value>`, stack probes for their dynamic allocas and value-witness copies: 40 % of
    /// the `batch-writes` profile [O]. Keeping the generic part tiny and `@inlinable` lets the caller's specialization
    /// do it with static types.
    @usableFromInline
    func beginRead(_ id: AttributeID, unprefetched: Bool = false) -> NodeBox? {
        assertOwnThread()
        let s = storage
        if let running = ThreadLocalGraph.current() {
            precondition(running === self || running.storage.graphTag == s.graphTag, "attribute references can't cross graph namespaces")
        }
        precondition(s.table.isLive(id), "reading a dead attribute (its subgraph was invalidated)")
        let index = id.index
        let n = Int(index)
        let state = s.table.state[n]
        if state & NodeState.indirect != 0 { return nil }
        // Native drains the update callbacks only when a rule is read, never an input [O].
        if s.hasAnyPendingUpdateCallback, isCountedRule(index) {
            flushUpdateCallbackIfReady()
        }
        return beginValidatedRuleRead(index: index, n: n, unprefetched: unprefetched)
    }

    func readCachedValue<Value>(of attribute: Attribute<Value>, options: AGCachedValueOptions) -> Value {
        finishRead(beginRead(attribute.id, unprefetched: !options.contains(.option1)).unsafelyUnwrapped, as: Value.self)
    }

    /// The generic slow path of ``value(of:)`` for an indirect attribute (or a dead one, which stops the program).
    @usableFromInline
    func readIndirect<Value>(_ attribute: Attribute<Value>, unprefetched: Bool = false) -> Value {
        // An indirect attribute counts as the rule (or input) it resolves to, as `clearNeedsUpdateFlags` does. The
        // resolution is only needed when a callback could fire, so the common read pays nothing for it (an extra
        // `resolveIndirect` per read cost +15 % on the 20,000-indirect benchmark, measured since 5466663).
        if hasAnyPendingUpdateCallback, let node = resolveTerminalLiveNode(attribute.id) {
            if table.state[Int(node)] & NodeState.isRule != 0 { flushUpdateCallbackIfReady() }
        }
        return read(attribute, unprefetched: unprefetched)
    }

    /// The non-indirect part of ``read(_:)``: brings the node up to date, records the read and returns its box. The
    /// caller takes the value out and then calls ``endRead()``.
    @usableFromInline
    func beginRuleRead(_ id: AttributeID) -> NodeBox? {
        let s = storage
        precondition(s.table.isLive(id), "reading a dead attribute (its subgraph was invalidated)")
        let index = id.index
        let n = Int(index)
        if s.table.state[n] & NodeState.indirect != 0 { return nil }
        return beginValidatedRuleRead(index: index, n: n)
    }

    @inline(__always)
    func beginValidatedRuleRead(index: UInt32, n: Int, unprefetched: Bool = false) -> NodeBox {
        let s = storage
        s.readEpoch &+= 1
        let state = s.table.state[n]
        if s.frames.isEmpty && isCountedRule(index) {
            s.transactionCount &+= 1
            if s.needsUpdateFlag { clearNeedsUpdateFlags() }
        }
        // Read from outside a rule, an input that has a value is not brought up to date through the edges `addInput` gave it: native returns what it
        // holds and leaves its sources alone (fuzzer seeds 1995, 24432, 62457; `ver19a3`).
        let isPlainInput = state & NodeState.isRule == 0 && state & NodeState.hasValue != 0 && s.evaluatingNode == Graph.noNode
        if state & NodeState.dirty != 0 && !isPlainInput {
            // Parity with Apple: a dirty input read here, even inside a resumable rule, updates synchronously.
            // Only a read made while a rule runs nests: the top-level read from outside a rule starts from the loop.
            let nests = s.evaluatingNode != Graph.noNode
            if nests {
                precondition(!nestedUpdateWouldExhaustStack(),
                             "a closure rule read a dirty input too deep for the native stack: use makeResumableRule for deep chains")
                s.nestedUpdateDepth &+= 1
                if s.nestedUpdateDepth > s.maxNestedUpdateDepth { s.maxNestedUpdateDepth = s.nestedUpdateDepth }
            }
            update(index)
            if nests { s.nestedUpdateDepth &-= 1 }
        }
        if s.evaluatingNode != Graph.noNode { recordRead(of: index, by: s.evaluatingNode, unprefetched: unprefetched) }
        return s.table.box(at: index)
    }

    /// Offset projections and indirects are transparent to native graph counters: only their ultimate source can start a transaction.
    func isCountedRule(_ index: UInt32) -> Bool {
        var node = index
        while true {
            let box = table.box(at: node)
            if table.state[Int(node)] & NodeState.indirect != 0,
               let ind = box as? AnyIndirectNode,
               table.isLive(ind.source) {
                node = ind.source.index
                continue
            }
            if let source = box.offsetSource {
                node = source.index
                continue
            }
            return table.state[Int(node)] & NodeState.isRule != 0
        }
    }

    /// Takes the value out of the box that ``beginRead(_:)`` or ``beginRuleRead(_:)`` returned and ends the read.
    @inlinable
    @inline(__always)
    func finishRead<Value>(_ box: NodeBox, as type: Value.Type) -> Value {
        #if DEBUG && !SAG_UNCHECKED
        guard let node = box as? TypedNode<Value> else {
            preconditionFailure("the attribute does not hold a value of type \(Value.self)")
        }
        #else
        let node = unsafeDowncast(box, to: TypedNode<Value>.self)
        #endif
        let value = node.value.unsafelyUnwrapped
        endRead()
        return value
    }

    /// Ends a read. Native AttributeGraph delivers nothing here: the invalidations a rule asked for wait for the next explicit update or
    /// invalidation (oracle scenarios `invalidate-graph-list-order`, `invalidate-graph-list-live`, `invalidate-freeing-timing`).
    @inline(__always)
    @usableFromInline
    func endRead() {}

    /// Options for ``value(of:options:)`` (the `options` argument of `AGGraphGetValue` in native AttributeGraph).
    ///
    /// Values measured on macOS 15.8.3: options `0` and `2` behave the same in every probe [O]; `4` and `6` (`2 | 4`)
    /// also behave the same [O]. What bit `2` means beyond that is not known [?].
    public struct ReadOptions: OptionSet, Sendable {
        /// The raw option bits.
        public let rawValue: UInt32
        /// Creates the options from their raw bits.
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Native option bit 2: the read records a dependency edge. This is also the default, so it changes nothing
        /// by itself [O] (a rule with no earlier edge reading with `2` is re-evaluated when the source changes).
        public static let dependency = ReadOptions(rawValue: 2)

        /// Native option bit 4: the read does not record a dependency edge, inside or outside a rule [O]. It wins over
        /// ``dependency`` when both are set [O].
        public static let noDependency = ReadOptions(rawValue: 4)
    }

    /// The value of an attribute, bringing it up to date first if it is dirty, with the read behavior chosen by
    /// `options` (`AGGraphGetValue` with options in native AttributeGraph).
    ///
    /// With ``ReadOptions/noDependency`` the read adds no edge to the running rule [O] (a rule that reads only this way
    /// is not re-evaluated when the source changes: values `[10, 10]`, 1 run). The up-to-date value is still computed.
    /// An edge that a normal read of the same attribute recorded earlier in the same run is kept [O]. An edge from an
    /// earlier run is pruned if the later run reads only with `noDependency` [O]. Outside a rule every option returns
    /// the current value and creates no edge [O].
    public func value<Value>(of attribute: Attribute<Value>, options: ReadOptions) -> Value {
        if options.contains(.noDependency) {
            return withoutUpdate { value(of: attribute) }
        }
        return value(of: attribute)
    }

    /// Reads `attribute` with `options` and reports whether its value changed (`_AGGraphGetValue` /
    /// `_AGGraphGetInputValue`). When `options` sets bit 2 (`noDependency`) or there is no active consumer,
    /// no dependency edge is recorded and `changed` follows `AG::Graph::value_ref`: `false` for inputs and
    /// clean rules, and `true` only when a dirty or uninitialized rule changes its value during this read.
    func changedValue<Value>(
        of attribute: Attribute<Value>,
        for consumer: UInt32,
        options: AGValueOptions
    ) -> (value: Value, changed: Bool) {
        let result = valueAndFlags(of: attribute, for: consumer, options: options)
        return (result.value, result.flags.contains(.changed))
    }

    /// Reads `attribute` with `options` and returns its value and `AGChangedValueFlags` (`_AGGraphGetValue` →
    /// `AG::Graph::input_value_ref_slow` in native AttributeGraph).
    func valueAndFlags<Value>(
        of attribute: Attribute<Value>,
        for consumer: UInt32,
        options: AGValueOptions
    ) -> (value: Value, flags: AGChangedValueFlags) {
        let readOptions = ReadOptions(rawValue: options.rawValue)
        if readOptions.contains(.noDependency) || consumer == Graph.noNode {
            if let target = resolveTerminalLiveNode(attribute.id) {
                let t = Int(target)
                let stateBefore = table.state[t]
                if stateBefore & NodeState.isRule != 0 {
                    let wasDirty = stateBefore & NodeState.dirty != 0
                    let hadValue = stateBefore & NodeState.hasValue != 0
                    let versionBefore = table.versions[t]
                    let value = withoutUpdate { self.value(of: attribute) }
                    if !wasDirty && hadValue {
                        return (value, [])
                    }
                    let changed = !hadValue || table.versions[t] != versionBefore
                    return (value, changed ? .changed : [])
                }
            }
            let value = withoutUpdate { self.value(of: attribute) }
            return (value, [])
        }
        // A context that names another attribute than the one that is evaluating: native `_AGGraphGetInputValue` adds the edge to the
        // attribute the context holds and reports the edge's own changed bit (measured with `RuleContext` and `AnyRuleContext`).
        // Native `input_value_ref_slow` stores `options & 1` in the edge and passes it to `add_input`: the edge does not bring a dirty
        // source up to date before the reader runs (`UpdateStack::update`; probe `lim`, family `o`).
        let unprefetched = options.contains(.inputOptionsUnprefetched)
        let value: Value
        var flags: AGChangedValueFlags
        if consumer != evaluatingNode {
            requireDirectReader(consumer)
            value = withoutUpdate { self.value(of: attribute, options: readOptions) }
            flags = (recordExternalRead(of: attribute.id.index, by: consumer, unprefetched: unprefetched) ?? true) ? .changed : []
        } else {
            let source = attribute.id.index
            let versionBefore = unprefetched ? table.versions[Int(source)] : 0
            if unprefetched {
                if let box = beginRead(attribute.id, unprefetched: true) {
                    value = finishRead(box, as: Value.self)
                    // The source of an unprefetched edge can still be dirty when the reader's run begins and change while the body reads
                    // it: native `mark_changed` then sets the changed bit `0x8` of the reader's edge, which this run reports.
                    if table.versions[Int(source)] != versionBefore { setInputChanged(of: consumer, source: source) }
                } else {
                    value = readIndirect(attribute, unprefetched: true)
                }
            } else {
                value = self.value(of: attribute, options: readOptions)
            }
            flags = (inputChanged(of: consumer, source: attribute.id.index) ?? true) ? .changed : []
        }
        if options.contains(.inputOptionsSyncMainRef),
           !_isPOD(Value.self),
           sourceRequiresMainRef(attribute.id) {
            table.state[Int(consumer)] |= NodeState.requiresMainThread
            flags.insert(.requiresMainThread)
        }
        return (value, flags)
    }

    private func sourceRequiresMainRef(_ id: AttributeID) -> Bool {
        var current = id
        while table.isLive(current) {
            let index = current.index
            let box = table.box(at: index)
            if table.state[Int(index)] & NodeState.indirect != 0,
               let ind = box as? AnyIndirectNode {
                current = ind.source
                continue
            }
            if let offSrc = box.offsetSource {
                current = offSrc
                continue
            }
            let typeFlags = box.bodyTypeFlags
            return typeFlags.contains(.mainThread) && !typeFlags.contains(.asyncThread) && box.isNonPODValue
        }
        return false
    }

    /// The read itself, for callers that already know the running graph is this one (`Attribute.value` found it in
    /// the thread-local slot, so it skips the second lookup).
    @inline(__always)
    @usableFromInline
    func read<Value>(_ attribute: Attribute<Value>, unprefetched: Bool = false) -> Value {
        precondition(table.isLive(attribute.id), "reading a dead attribute (its subgraph was invalidated)")
        let index = attribute.id.index
        let n = Int(index)

        // An indirect attribute redirects to another attribute: bringing the indirect up to date updates its source,
        // and the reader records a single dependency edge on the indirect attribute itself.
        if table.state[n] & NodeState.indirect != 0 {
            readEpoch &+= 1
            let updatedIndirect = table.state[n] & NodeState.dirty != 0
            if updatedIndirect {
                precondition(!isResumingStep, "a resumable rule must poll a dirty input and return needsInput")
                update(index)
            }
            if evaluatingNode != Graph.noNode { recordRead(of: index, by: evaluatingNode, unprefetched: unprefetched) }
            if let reader = offsetFieldReaders[index] {
                guard let result = reader() as? Value else {
                    preconditionFailure("offsetFieldReaders: projected field type mismatch")
                }
                return result
            }
            let resolved = resolveIndirect(attribute)
            if frames.isEmpty && table.state[Int(resolved.id.index)] & NodeState.isRule != 0 { transactionCount &+= 1; if needsUpdateFlag { clearNeedsUpdateFlags() } }
            if let reader = offsetFieldReaders[resolved.id.index] {
                guard let result = reader() as? Value else {
                    preconditionFailure("offsetFieldReaders: projected field type mismatch")
                }
                return result
            }
            if !updatedIndirect, table.state[Int(resolved.id.index)] & NodeState.dirty != 0 {
                precondition(!isResumingStep, "a resumable rule must poll a dirty input and return needsInput")
                update(resolved.id.index)
            }
            let value = typedNode(resolved).value.unsafelyUnwrapped
            return value
        }

        return finishRead(beginRuleRead(attribute.id).unsafelyUnwrapped, as: Value.self)
    }

    /// Runs `body` without recording dependency edges on the currently evaluating rule (`Graph.withoutUpdate` in
    /// native AttributeGraph).
    ///
    /// Dirty attributes read inside `body` still evaluate normally to produce their up-to-date value, but no edge is
    /// added from those attributes to the outer rule.
    public func withoutUpdate<T>(_ body: () -> T) -> T {
        assertOwnThread()
        let previousNode = evaluatingNode
        let previousResuming = isResumingStep
        evaluatingNode = Graph.noNode
        isResumingStep = false
        defer {
            evaluatingNode = previousNode
            isResumingStep = previousResuming
        }
        return body()
    }

    /// Runs `body` with a scoped update frame for `node` (`_AGGraphWithUpdate` / `AG::Graph::with_update`).
    ///
    /// Installs the graph in thread-local storage and pushes a frame onto `frames` so `AnyAttribute.current`,
    /// dependency recording, and `threadUpdating` / `contextThreadUpdating` observe `node`, without setting
    /// `NodeState.evaluating` on the node itself (so `outputValue()` / `setOutputValue(_:)` still require
    /// the node to be actively evaluating its value).
    func withUpdate(node: UInt32, _ body: () -> Void) {
        assertOwnThread()
        let n = Int(node)
        precondition(
            table.state[n] & NodeState.indirect == 0 && !table.box(at: node).isOffsetAttribute,
            "non-direct attribute id: \(node)"
        )
        let previousGraph = ThreadLocalGraph.install(self)
        let previousNode = evaluatingNode
        frames.append(UpdateFrame(node: node, next: 0, isCancelled: isCurrentFrameCancelled))
        evaluatingNode = node
        defer {
            evaluatingNode = previousNode
            frames.removeLast()
            ThreadLocalGraph.set(previousGraph)
        }
        body()
    }

    /// Static convenience for ``withoutUpdate(_:)-5k18s`` that uses the graph whose rule is currently running on this
    /// thread (or runs `body` directly if no rule is running).
    public static func withoutUpdate<T>(_ body: () -> T) -> T {
        let token = clearUpdate()
        defer { setUpdate(token) }
        return body()
    }

    private final class UpdateToken {
        let graph: Graph?
        let evaluatingNode: UInt32
        let isResumingStep: Bool

        init(graph: Graph?, evaluatingNode: UInt32, isResumingStep: Bool) {
            self.graph = graph
            self.evaluatingNode = evaluatingNode
            self.isResumingStep = isResumingStep
        }
    }

    /// Clears the current thread-local rule update state and returns an opaque token to restore it later via
    /// ``setUpdate(_:)`` (`AGGraphClearUpdate` in native AttributeGraph).
    ///
    /// [O] Returns a non-nil opaque token even when called nested or outside a rule; reads performed while cleared do
    /// not record dependency edges. Every `clearUpdate()` call must be balanced with ``setUpdate(_:)`` to release the
    /// retained token.
    public static func clearUpdate() -> UnsafeRawPointer? {
        guard let graph = ThreadLocalGraph.current() else {
            let empty = UpdateToken(graph: nil, evaluatingNode: Graph.noNode, isResumingStep: false)
            return UnsafeRawPointer(Unmanaged.passRetained(empty).toOpaque())
        }
        graph.assertOwnThread()
        let token = UpdateToken(graph: graph, evaluatingNode: graph.evaluatingNode, isResumingStep: graph.isResumingStep)
        graph.evaluatingNode = Graph.noNode
        graph.isResumingStep = false
        return UnsafeRawPointer(Unmanaged.passRetained(token).toOpaque())
    }

    /// Restores the thread-local rule update state from a token returned by ``clearUpdate()`` (`AGGraphSetUpdate` in
    /// native AttributeGraph).
    public static func setUpdate(_ token: UnsafeRawPointer?) {
        guard let token else { return }
        let state = Unmanaged<UpdateToken>.fromOpaque(token).takeRetainedValue()
        guard let graph = state.graph else { return }
        graph.assertOwnThread()
        graph.evaluatingNode = state.evaluatingNode
        graph.isResumingStep = state.isResumingStep
    }

    /// The attribute whose rule is running on this thread, or `nil` outside a rule (`AGGraphGetCurrentAttribute` in
    /// native AttributeGraph).
    ///
    /// [O] `nil` outside any rule and while the update state is cleared (``clearUpdate()``, ``withoutUpdate(_:)-5k18s``);
    /// inside a rule it is that rule's attribute, on every run; inside a rule nested by a read it is the inner
    /// attribute, and back in the outer body it is the outer one again; the same for stateful rules. A resumable rule's
    /// steps are an engine feature without a native counterpart [?].
    public static var currentAttribute: AnyAttribute? {
        guard let graph = ThreadLocalGraph.current(), graph.evaluatingNode != Graph.noNode else { return nil }
        let node = graph.evaluatingNode
        return AnyAttribute(id: AttributeID(index: node, generation: graph.table.generations[Int(node)]))
    }

    /// Whether the running rule was modified by its own write (`AGAttribute.currentWasModified` in native AttributeGraph,
    /// a static getter there). Read from the rule's self-modified bit, which the oracle scenarios
    /// `current-attribute-was-modified*` measure against native.
    public static var currentWasModified: Bool {
        guard let graph = ThreadLocalGraph.current(), graph.evaluatingNode != Graph.noNode else { return false }
        return (graph.table.state[Int(graph.evaluatingNode)] & NodeState.selfModified) != 0
    }

    /// Whether `attribute` currently holds a computed or initial value (`Attribute.hasValue` in native
    /// AttributeGraph).
    ///
    /// Inputs always report `true`; rules report `false` until they have completed their first evaluation. An indirect or offset
    /// attribute has a non-direct identifier, which stops the program as natively; ask its source instead.
    public func hasValue<Value>(of attribute: Attribute<Value>) -> Bool {
        hasValue(of: attribute.erased)
    }

    /// Whether `attribute` currently holds a computed or initial value (`AnyAttribute.hasValue` in native
    /// AttributeGraph).
    public func hasValue(of attribute: AnyAttribute) -> Bool {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "hasValue(of:): the attribute is dead")
        // Native `_AGGraphHasValue` (`0x1b1a6d7a0`) stops the program for a non-direct identifier (`tst w0,#3`): the one of an indirect or of an
        // offset attribute. `IndirectAttribute.source` is the attribute to ask.
        precondition(table.state[Int(attribute.id.index)] & NodeState.indirect == 0 && !table.box(at: attribute.id.index).isOffsetAttribute,
                     "hasValue(of:): non-direct attribute id: \(attribute.id.index)")
        return table.state[Int(attribute.id.index)] & NodeState.hasValue != 0
    }

    /// Brings `attribute` up to date if it is dirty, without recording a dependency edge on any currently running rule
    /// (`Attribute.updateValue()` in native AttributeGraph).
    public func updateValue<Value>(of attribute: Attribute<Value>) {
        updateValue(of: attribute.erased)
    }

    /// Brings `attribute` up to date if it is dirty, without recording a dependency edge on any currently running rule
    /// (`AnyAttribute.updateValue()` / `AGGraphUpdateValue` in native AttributeGraph). Requires a direct attribute ID.
    public func updateValue(of attribute: AnyAttribute) {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "updateValue(of:): the attribute is dead")
        let index = attribute.id.index
        let n = Int(index)
        precondition(table.state[n] & NodeState.indirect == 0 && !table.box(at: index).isOffsetAttribute,
                     "updateValue(of:): non-direct attribute id")
        withoutUpdate {
            if table.state[n] & NodeState.dirty != 0 {
                update(index)
            }
        }
    }

    /// Resolves indirect attributes and brings the target attribute up to date without recording a dependency edge
    /// (`AGGraphPrefetchValue` in native AttributeGraph).
    func prefetchValue(of attribute: AnyAttribute) {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "prefetchValue(of:): the attribute is dead")
        var current = attribute.id
        while table.isLive(current), table.state[Int(current.index)] & NodeState.indirect != 0 {
            let box = table.box(at: current.index) as! AnyIndirectNode
            current = box.source
        }
        guard table.isLive(current) else { return }
        let index = current.index
        let n = Int(index)
        withoutUpdate {
            if table.state[n] & NodeState.dirty != 0 {
                update(index)
            }
        }
    }

    /// Asserts that `attribute` is alive and structurally valid in the graph (`Attribute.validate()` in native
    /// AttributeGraph). Does not evaluate dirty rules or record dependency edges.
    public func validate<Value>(_ attribute: Attribute<Value>) {
        validate(attribute.erased)
    }

    /// Asserts that `attribute` is alive and structurally valid in the graph (`AnyAttribute.validate()` in native
    /// AttributeGraph). Does not evaluate dirty rules or record dependency edges.
    public func validate(_ attribute: AnyAttribute) {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "validate(_:): the attribute is dead")
    }

    /// Marks a rule attribute dirty and pending so it is forced to re-evaluate on its next read even if none of its
    /// inputs changed (`Attribute.invalidateValue()` in native AttributeGraph), and propagates dirty to its readers.
    public func invalidateValue<Value>(of attribute: Attribute<Value>) {
        invalidateValue(of: attribute.erased)
    }

    /// Marks a rule attribute dirty and pending so it is forced to re-evaluate on its next read even if none of its
    /// inputs changed (`AnyAttribute.invalidateValue()` in native AttributeGraph), and propagates dirty to its readers.
    ///
    /// Like native AttributeGraph, a rule that is running and tracking its reads must not call it: the program stops
    /// ("setting value during update"). Inside ``withoutUpdate(_:)-5k18s`` the call is accepted. To change a rule from
    /// inside another rule, use ``mutateBody(of:as:invalidating:_:)`` with `invalidating: true`.
    public func invalidateValue(of attribute: AnyAttribute) {
        assertOwnThread()
        precondition(evaluatingNode == Graph.noNode, "invalidateValue(of:): setting value during update")
        precondition(table.isLive(attribute.id), "invalidateValue(of:): the attribute is dead")
        invalidateRuleValue(attribute)
    }

    /// Marks every live rule attribute dirty and pending, so each one re-evaluates on its next read while keeping its
    /// stored value (`AGGraphInvalidateAllValues` in native AttributeGraph; the oracle scenario
    /// `invalidate-all-values` measures that `hasValue` stays true and the read runs the rule again). Input attributes
    /// are not touched. Like ``invalidateValue(of:)-(AnyAttribute)``, it must not run inside a rule.
    public func invalidateAllValues() {
        assertOwnThread()
        precondition(!isInvalidated, "invalidated graph")
        let target = storageGraph
        precondition(target.evaluatingNode == Graph.noNode, "invalidateAllValues(): setting value during update")
        for n in 0..<target.table.slotCount {
            guard target.table.isLive(index: UInt32(n)), target.table.state[n] & NodeState.isRule != 0 else { continue }
            target.invalidateRuleValue(AnyAttribute(id: AttributeID(index: UInt32(n), generation: target.table.generations[n])))
        }
    }

    /// The invalidation shared by ``invalidateValue(of:)-(AnyAttribute)`` and ``mutateBody(of:as:invalidating:_:)``;
    /// it does not check whether a rule is running.
    func invalidateRuleValue(_ attribute: AnyAttribute, propagatingAlreadyDirty: Bool = true) {
        let index = attribute.id.index
        let n = Int(index)
        precondition(table.state[n] & NodeState.isRule != 0, "invalidateValue(of:): only rule attributes can be invalidated")
        let wasDirty = table.state[n] & NodeState.dirty != 0
        table.state[n] |= NodeState.dirty | NodeState.pending | NodeState.selfModified
        if table.flags[n] != 0 { subgraphs.markDirtyFlags(table.flags[n], on: table.owner(at: index)) }
        if !wasDirty && (table.state[n] & NodeState.observed != 0) {
            queueNotification(index)
        }
        if !wasDirty || propagatingAlreadyDirty { propagateDirty(from: index) }
        flushNotifications()
    }

    /// Mutates the stored ``Rule`` or ``StatefulRule`` body of `attribute` in place (`Attribute.mutateBody` in native
    /// AttributeGraph).
    ///
    /// When `invalidating` is `true`, ``invalidateValue(of:)-(Attribute<Value>)`` is called after `body` finishes so
    /// the attribute and its readers are marked dirty and the rule is forced to re-run on its next read. When
    /// `invalidating` is `false`, the attribute's dirty state is left untouched.
    public func mutateBody<R, Value>(of attribute: Attribute<Value>, as type: R.Type, invalidating: Bool,
                                     _ body: (inout R) -> Void) {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "mutateBody(of:as:invalidating:_:): the attribute is dead")
        let box = table.box(at: attribute.id.index)
        guard box.mutateRuleBody(as: type, body) else {
            preconditionFailure("mutateBody(of:as:invalidating:_:): the attribute does not hold a rule of type \(R.self)")
        }
        // An input has no rule to re-run: native keeps its value when asked to invalidate it after `mutateBody` (`api8d`, v=10).
        if invalidating, table.state[Int(attribute.id.index)] & NodeState.isRule != 0 {
            invalidateRuleValue(attribute.erased, propagatingAlreadyDirty: false)
            if evaluatingNode != Graph.noNode {
                // Readers on the update stack keep this update's value but stay dirty (native parity).
                for reader in table.outputs[Int(attribute.id.index)]
                where table.state[Int(reader)] & NodeState.evaluating != 0 {
                    table.state[Int(reader)] |= NodeState.staysDirty
                }
            }
        }
    }

    /// Ends a frame of a node marked ``NodeState/staysDirty``: the node is dirty again, and so are its readers.
    @inline(__always)
    func settleStaysDirty(_ node: UInt32) {
        let n = Int(node)
        guard table.state[n] & NodeState.staysDirty != 0 else { return }
        table.state[n] = (table.state[n] & ~NodeState.staysDirty) | NodeState.dirty
        propagateDirty(from: node)
    }

    // MARK: Writing

    /// Writes a new value into an input attribute. If it counts as equal under the attribute's comparison policy,
    /// nothing happens; otherwise the version rises, the readers are marked dirty and observers are notified.
    ///
    /// The generic part is inlined into the caller so the comparison and the store are specialized for `Value`, the way
    /// ``value(of:)`` is: compiled once here, generic, every write asked the runtime for the metadata of
    /// `Optional<Value>` and copied the old and new values through value witnesses [O].
    @inlinable
    public func setValue<Value>(_ value: Value, for attribute: Attribute<Value>) {
        guard let box = beginWrite(attribute.id) else { return setValueSlowly(value, for: attribute) }
        #if DEBUG && !SAG_UNCHECKED
        guard let node = box as? TypedNode<Value> else {
            preconditionFailure("the attribute does not hold a value of type \(Value.self)")
        }
        #else
        let node = unsafeDowncast(box, to: TypedNode<Value>.self)
        #endif
        if node.store(value) { endWrite(attribute.id.index) }
    }

    /// The checks of ``setValue(_:for:)``. Returns the box of a plain input when the write can take the fast path (the
    /// attribute is not indirect and no edge of the graph is compared partially), `nil` otherwise.
    @usableFromInline
    func beginWrite(_ id: AttributeID) -> NodeBox? {
        assertOwnThread()
        precondition(table.isLive(id), "setValue(_:for:): the attribute is dead (its subgraph was invalidated)")
        let index = Int(id.index)
        // `AGGraphSetValue` stops on a non-direct identifier before `value_set` runs (``setValueSlowly(_:for:)``).
        if table.state[index] & NodeState.indirect != 0 { return nil }
        // Native `value_set` stops when the attribute has at least one input edge and already has a value (`can only set initial value of computed
        // attributes`, decompiled 15.8.3; `ver14b3b`, matrix A of the oracle). So an input that was given an edge cannot be written, a rule
        // that has not run can (it keeps running on its next read), and a rule that read something cannot. An indirect attribute keeps an edge to
        // its source and is written through it.
        precondition(table.inputs[index].isEmpty || table.state[index] & NodeState.hasValue == 0,
                     "setValue(_:for:): can only set initial value of computed attributes")
        // Then, during an update of this graph, its `.cold.1` stops only when the node has an output edge or is on the update stack (15.8.3
        // `0x1b1a7e254`: `+0x14 > 0x1f`, or bits `0xc0` of `+0`). Any other write goes through (`WriteDuringUpdateTests`).
        if evaluatingNode != Graph.noNode {
            precondition(!hasNativeOutputEdge(UInt32(index)) && table.state[index] & NodeState.evaluating == 0,
                         "setting value during update: \(id.rawValue)")
        }
        if hasPartialEdgeComparison { return nil }
        return table.box(at: id.index)
    }

    /// Whether `node` has an output edge as native counts them. An offset attribute is an indirect node here, with an edge from its
    /// source, but natively it adds none (`add_indirect_attribute` adds an input dependency only for a mutable indirect, 15.7.9 C
    /// `0x18a8784b4`), and a rule that reads it has its edge on the source. So an offset among the outputs counts by its own outputs,
    /// walked with an explicit stack (`OffsetWriteTests`).
    func hasNativeOutputEdge(_ node: UInt32) -> Bool {
        var pending = [node]
        while let next = pending.popLast() {
            for output in table.outputs[Int(next)] {
                guard table.state[Int(output)] & NodeState.indirect != 0, offsetIndirects[output] != nil else { return true }
                pending.append(output)
            }
        }
        return false
    }

    /// What a write that changed the value of input `node` does after storing it: bumps the versions, marks the readers
    /// dirty and notifies observers.
    @usableFromInline
    func endWrite(_ node: UInt32) {
        let index = Int(node)
        let isFirstValue = table.state[index] & NodeState.hasValue == 0
        markFirstValue(of: index)
        // Native `value_set_internal` never touches the dirty bits of the node it writes (15.8.3, `0x1b1a54b5c`…): a rule that never ran
        // keeps them, so it still runs on its next read and its result replaces the written value (matrix A: `ecDst=1`), while a rule that
        // already ran keeps the written value until it is dirtied again (`RuleWriteTests`). `markFirstValue` cleared them on a first value.
        if isFirstValue && table.state[index] & NodeState.isRule != 0 { table.state[index] |= NodeState.dirty | NodeState.pending }
        globalVersion &+= 1
        changeCount &+= 1
        table.versions[index] &+= 1
        markChangedEdges(of: node)
        if table.state[index] & NodeState.observed != 0 { queueNotification(node) }
        propagateDirty(from: node)
        flushNotifications()
    }

    /// The generic path of ``setValue(_:for:)`` once its checks passed: an indirect attribute, or a graph with partial
    /// edge comparisons.
    @usableFromInline
    func setValueSlowly<Value>(_ value: Value, for attribute: Attribute<Value>) {
        let index = Int(attribute.id.index)
        // Native `AGGraphSetValue` stops when the identifier is not a direct one, and an indirect attribute (or an offset one) is not: only a node can be written.
        if table.state[index] & NodeState.indirect != 0 {
            preconditionFailure("non-direct attribute id: \(attribute.id.index)")
        }

        let oldValue = hasPartialEdgeComparison ? typedNode(attribute).value : nil
        guard typedNode(attribute).store(value) else { return }
        markFirstValue(of: index)
        globalVersion &+= 1
        changeCount &+= 1
        table.versions[index] &+= 1
        markChangedEdges(of: UInt32(index), oldValue: oldValue, newValue: oldValue == nil ? nil : value)
        if table.state[index] & NodeState.observed != 0 { queueNotification(UInt32(index)) }
        if let oldValue {
            evaluateEdgeComparators(for: UInt32(index), oldValue: oldValue, newValue: value)
        }
        propagateDirty(from: UInt32(index))
        flushNotifications()
    }

    // MARK: Updating

    /// Counts a top-level update; an indirect attribute is transparent, so its update is counted when it reaches its first rule.
    private func countTopLevelUpdate(_ root: UInt32) {
        let s = storage
        if s.table.state[Int(root)] & NodeState.indirect != 0 || s.table.box(at: root).isOffsetAttribute {
            s.countsUpdateOnNextRule = true
        } else { s.updateCount &+= 1 }
    }

    /// Brings a dirty node up to date with an explicit stack: no recursion that depends on the graph's depth.
    ///
    /// A dirty node verifies its previous input edges in ascending attribute index order. It updates dirty prefetched
    /// inputs first and treats a dirty unprefetched input as a reason to run. Its rule also runs if a version changed,
    /// the node never ran, or an input was lost. Otherwise the rule is skipped and the node is marked clean.
    ///
    /// A rule that reads an input it did not read before reaches this function again from inside the rule; that
    /// nested call still uses the native stack and is the documented limit that M4 removes.
    func update(_ root: UInt32, countedByHandler: Bool = false) {
        // A main-thread rule updated from the top goes through the handler once: native `update_attribute` gets result 3 from
        // `UpdateStack::update`, calls `call_main_handler`, which turns the handler off while the closure runs (so the rules
        // read inside do not call it again) and counts one more main update (oracle scenarios `f0` to `f7`, `c1`, `c4`, `c7`).
        // The update itself is counted before the handler runs and the handler pass after it returns (oracle trace of
        // `updates` / `mainThreadUpdates` read inside and after the handler).
        if frames.isEmpty, !countedByHandler, let handler = mainThreadHandler {
            countTopLevelUpdate(root)
            mainThreadHandler = nil
            var ran = false
            handler { ran = true; self.update(root, countedByHandler: true) }
            mainThreadHandler = handler
            mainHandlerPasses &+= 1
            precondition(ran, "the main thread handler did not run the update")
            return
        }
        let base = frames.count
        let s = storage
        if base == 0, !countedByHandler { countTopLevelUpdate(root) }
        defer {
            s.countsUpdateOnNextRule = false
            if base == 0, !s.outputScratch.isEmpty { s.outputScratch.removeAll() }
        }
        push(root)
        outer: while s.frames.count > base {
            let top = s.frames.count - 1
            let node = s.frames[top].node
            let n = Int(node)
            if s.frames[top].isCancelled {
                // A resumable rule cancelled while suspended (`next < 0`) has already run some steps: it retries like a cancelled step.
                // The input it was waiting on becomes an edge now, as a closure rule's synchronous read records it before the read's
                // update: the retry brings it up to date before its first step and sees it as changed.
                if s.frames[top].next < 0 {
                    if s.frames[top].waiting != Graph.noNode { recordRead(of: s.frames[top].waiting, by: node) }
                    cancelResumableEvaluation(of: n)
                    s.frames.removeLast()
                    continue
                }
                // Native pops a cancelled frame and only clears its updating bit: the node keeps the dirty and pending bits it had (`ver39`, 4b: 89, not 91).
                s.table.state[n] = s.table.state[n] & ~NodeState.evaluating
                s.frames.removeLast()
                continue
            }
            if s.frames[top].next < 0 {
                advanceResumable(top: top, firstStep: false)
                continue
            }
            var mustRun = s.table.state[n] & NodeState.hasValue == 0 || s.table.state[n] & NodeState.pending != 0
                || s.frames[top].inputChanged

            let i = Int(s.frames[top].next)
            // Common case: no partial edge comparator on this node and no offset attribute in the graph, so any changed
            // version means "must run" and the scan needs no dictionary lookup.
            if s.offsetIndirects.isEmpty && s.indirectRanges.isEmpty && (s.edgeComparators.isEmpty || s.edgeComparators[node] == nil) {
                var scan = s.table.scanInputs(of: n, from: i)
                if scan.changed { mustRun = true }
                // Native `UpdateStack::update` does not bring up to date an input whose subgraph waits to be invalidated: it counts it as
                // changed and goes on (fuzzer seeds 76354, 127117; decompiled 15.8.3).
                while scan.stop < s.table.inputs[n].count,
                      Graph.isSkippedInput(s.table, s.subgraphs, s.table.inputs[n][scan.stop].source) {
                    mustRun = true
                    scan = s.table.scanInputs(of: n, from: scan.stop + 1)
                    if scan.changed { mustRun = true }
                }
                if scan.stop < s.table.inputs[n].count {
                    s.frames[top].next = Int32(scan.stop)
                    s.frames[top].inputChanged = mustRun
                    push(s.table.inputs[n][scan.stop].source)
                    continue outer
                }
            } else {
                let stop = scanInputsWithComparators(node: node, from: i, mustRun: &mustRun)
                if stop < s.table.inputs[n].count {
                    s.frames[top].next = Int32(stop)
                    s.frames[top].inputChanged = mustRun
                    push(s.table.inputs[n][stop].source)
                    continue outer
                }
            }

            if s.table.state[n] & NodeState.indirect != 0 {
                if let box = s.table.box(at: node) as? AnyIndirectNode, s.table.isLive(box.source) {
                    let src = Int(box.source.index)
                    if s.table.state[src] & NodeState.dirty != 0 {
                        s.frames[top].next = Int32(s.table.inputs[n].count)
                        s.frames[top].inputChanged = mustRun
                        push(box.source.index)
                        continue outer
                    }
                    let currentSourceVersion = s.table.versions[src]
                    let sourceChanged = box.sourceRedirected || currentSourceVersion != box.sourceSeenVersion
                    box.sourceSeenVersion = currentSourceVersion
                    box.sourceRedirected = false
                    for idx in s.table.inputs[n].indices {
                        let edgeSource = Int(s.table.inputs[n][idx].source)
                        s.table.inputs[n][idx].seenVersion = s.table.versions[edgeSource]
                    }
                    if sourceChanged {
                        s.globalVersion &+= 1
                        s.table.versions[n] &+= 1
                    }
                }
                s.table.state[n] &= ~(NodeState.dirty | NodeState.evaluating | NodeState.pending)
                settleStaysDirty(node)
                s.frames.removeLast()
                continue
            }

            if mustRun {
                if s.table.state[n] & NodeState.resumable != 0 {
                    advanceResumable(top: top, firstStep: true)
                    continue
                }
                run(node)
            } else {
                s.table.state[n] &= ~(NodeState.dirty | NodeState.evaluating | NodeState.selfModified)
                settleStaysDirty(node)
            }
            s.frames.removeLast()
        }
    }

    func push(_ node: UInt32) {
        let s = storage
        let n = Int(node)
        precondition(s.table.state[n] & NodeState.evaluating == 0,
                     "cycle detected: an attribute depends on itself through its own rule")
        s.table.state[n] |= NodeState.evaluating
        // A node without a value that is first evaluated inside another update counts as one more update.
        if s.table.state[n] & NodeState.indirect == 0 && !s.table.box(at: node).isOffsetAttribute {
            if s.countsUpdateOnNextRule {
                s.countsUpdateOnNextRule = false
                s.updateCount &+= 1
            } else if !s.frames.isEmpty && s.table.state[n] & NodeState.hasValue == 0 {
                s.updateCount &+= 1
            }
        }
        s.frames.append(UpdateFrame(node: node, next: 0))
    }

    /// Runs the rule of a node, rebuilds its input edges from what it read and bumps its version if the value changed.
    private func run(_ node: UInt32) {
        let s = storage
        let n = Int(node)
        s.table.beginRun(of: n)

        let previousNode = s.evaluatingNode
        s.evaluatingNode = node
        // A run nested in a rule of this graph finds the thread-local slot already holding this graph: it is read, and
        // written (and restored) only when it holds something else. Swapping it unconditionally cost three
        // thread-local calls per run, and `pthread_get/setspecific` were 6 % of the `diamond-layers` profile [O].
        let previousGraph = ThreadLocalGraph.current()
        let swapsGraph = previousGraph !== self
        if swapsGraph { ThreadLocalGraph.set(self) }
        let previousSubgraph = s.activeSubgraph
        let owner = s.table.owner(at: node)
        let active = s.activeSubgraph ?? rootSubgraph.id
        if !s.subgraphs.isLive(active) || s.subgraphs.isFalling(index: active.index) {
            s.activeSubgraph = subgraphForCreating(in: owner)
        }

        s.recalculationCount &+= 1
        // Native `mark_changed` compares the range of an offset edge (or a typed comparator) whenever a value is stored,
        // also the one a rule just computed, not only the one written to an input.
        let oldValueForEdges: Any? = hasPartialEdgeComparison && s.table.state[n] & NodeState.hasValue != 0
            ? s.table.box(at: node).boxedValue() : nil
        s.runningBodies.append(node)
        s.runningBodyCount &+= 1
        var changed = s.table.box(at: node).evaluate(in: self, node: node)
        s.runningBodyCount &-= 1
        s.runningBodies.removeLast()
        if !s.outputWrites.isEmpty, s.outputWrites.remove(node) != nil { changed = true }
        var newValueForEdges: Any? = nil
        if changed, let oldValueForEdges, let newValue = s.table.box(at: node).boxedValue() {
            newValueForEdges = newValue
            evaluateEdgeComparators(for: node, oldValue: oldValueForEdges, newValue: newValue)
        }

        s.activeSubgraph = previousSubgraph
        if swapsGraph { ThreadLocalGraph.set(previousGraph) }
        s.evaluatingNode = previousNode

        if !s.frames.isEmpty, s.frames[s.frames.count - 1].isCancelled {
            // Native `UpdateStack::update` leaves a cancelled node dirty, clears its pending bit and keeps the `changed` bit of its input edges
            // (decompiled 15.8.3; `ver39`): the node runs again on the next read only if an edge was changed when the run began, which includes the
            // edges of a rule that had no value, and a rule that read nothing, or whose inputs had not changed, stays clean.
            // The edges that were changed keep that: the version they saw is made to differ from the current one, so the next read finds them changed
            // and runs the rule, with no pending bit (native reports 89 for a cancelled rule, not 91).
            // The edges read in the cancelled run keep their used bit `0x10` too, which no path clears when a run begins: they survive the next
            // complete run, which clears it at its end (loop `0x1b1a4e928` clears and prunes only when `state & 9 == 1`; D-L1, probe `lim` `d`).
            s.table.inputs[n].withUnsafeMutableBufferPointer { edges in
                for i in edges.indices {
                    if edges[i].changed { edges[i].seenVersion = s.table.versions[Int(edges[i].source)] &- 1 }
                    if edges[i].read { edges[i].keepForNextPrune = true }
                }
            }
            s.table.state[n] = (s.table.state[n] & ~(NodeState.evaluating | NodeState.pending)) | NodeState.dirty | NodeState.hasValue
            // The value the rule returned is stored as usual, so a reader sees it as changed (`ver39`, 4a with a parent).
            if changed {
                s.globalVersion &+= 1
                s.changeCount &+= 1
                s.table.versions[n] &+= 1
                markChangedEdges(of: node, oldValue: oldValueForEdges, newValue: newValueForEdges)
            }
            return
        }

        pruneEdges(of: node)
        if s.table.state[n] & NodeState.hasValue == 0 {
            // Native allocates the room for the value of a rule in the page when it first runs.
            let (size, alignment) = s.table.box(at: node).layoutOfValue(in: &s.nativeLayouts)
            _ = s.subgraphs.allocateInZone(of: owner, size: size, alignment: alignment)
        }
        s.table.state[n] = (s.table.state[n] & ~(NodeState.dirty | NodeState.evaluating | NodeState.pending | NodeState.selfModified))
            | NodeState.hasValue
        if changed {
            s.globalVersion &+= 1
            s.changeCount &+= 1
            s.table.versions[n] &+= 1
            markChangedEdges(of: node, oldValue: oldValueForEdges, newValue: newValueForEdges)
        }
        settleStaysDirty(node)
    }

    /// Where a running rule creates attributes when the caller's current subgraph is being invalidated: the subgraph
    /// that owns the rule (observed in native AttributeGraph), or, when that one is falling too, its nearest ancestor
    /// that is not (kept from M5; not observed natively). With a live caller subgraph, rules create there: evaluating a
    /// rule does not change the current subgraph, as in native AttributeGraph.
    func subgraphForCreating(in owner: UInt32) -> SubgraphID {
        if !subgraphs.isFalling(index: owner) {
            return subgraphs.id(at: owner)
        }
        var queue: [UInt32] = subgraphs.parents(of: owner)
        var visited: Set<UInt32> = [owner]
        var head = 0
        while head < queue.count {
            let candidate = queue[head]
            head += 1
            if !visited.insert(candidate).inserted { continue }
            if !subgraphs.isFalling(index: candidate) {
                return subgraphs.id(at: candidate)
            }
            for p in subgraphs.parents(of: candidate) where !visited.contains(p) {
                queue.append(p)
            }
        }
        return rootSubgraph.id
    }

    // MARK: What changed (for stateful rules)

    /// Native `_AGGraphGetInputValue` (`0x1b1a6d834`) stops the program when the reader of a read without option bit `4` is the
    /// identifier of an indirect or offset attribute (`"non-direct attribute id: %u"`), before it looks for the edge. The node that
    /// is evaluating is always direct, so only a reader named by a context reaches this check.
    func requireDirectReader(_ node: UInt32) {
        precondition(table.state[Int(node)] & NodeState.indirect == 0 && !table.box(at: node).isOffsetAttribute,
                     "non-direct attribute id: \(node)")
    }

    /// Marks the edge from `source` into `node` as changed for the rest of the current run, if it exists.
    func setInputChanged(of node: UInt32, source: UInt32) {
        let n = Int(node)
        var low = 0, high = table.inputs[n].count
        while low < high {
            let mid = (low + high) >> 1
            let midSource = table.inputs[n][mid].source
            if midSource == source { table.inputs[n][mid].changed = true; return }
            if midSource < source { low = mid + 1 } else { high = mid }
        }
    }

    /// Whether the edge from `source` into `node` was changed when the node's run began; `nil` if there is no such edge.
    @inline(__always)
    @usableFromInline
    func inputChanged(of node: UInt32, source: UInt32) -> Bool? {
        let edges = table.inputs[Int(node)]
        var low = 0, high = edges.count
        while low < high {
            let mid = (low + high) >> 1
            let midSource = edges[mid].source
            if midSource == source { return edges[mid].changed }
            if midSource < source { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    /// Whether any input edge of `node` was changed, ignoring `excluded`.
    ///
    /// Every edge the scan visits counts as read, so the end-of-run pruning keeps it; the scan stops at the first changed
    /// edge that is not excluded, so later edges are not marked (native `Graph::any_inputs_changed`, `0x1b1a5741c`, sets edge
    /// bit `0x10` before testing the changed bit `0x8`).
    @usableFromInline func anyInputChanged(of node: UInt32, excluding excluded: [UInt32]) -> Bool {
        let n = Int(node)
        for i in table.inputs[n].indices {
            table.inputs[n][i].read = true
            let edge = table.inputs[n][i]
            if edge.changed && !excluded.contains(edge.source) { return true }
        }
        return false
    }

    // MARK: Tracking

    /// Reads `input` and records a dependency edge against `reader` rather than the currently evaluating rule
    /// (`AGGraphGetInputValue` in native AttributeGraph).
    public func inputValue<Value>(of input: Attribute<Value>, for reader: AnyAttribute) -> Value {
        assertOwnThread()
        let result = withoutUpdate { value(of: input) }
        recordExternalRead(of: input.id.index, by: reader.id.index)
        return result
    }

    /// Reads `attribute` for the reader a context holds (`RuleContext`/`AnyRuleContext` subscript): the node that is evaluating reads
    /// as usual; another reader gets the edge, as `inputValue(of:for:)` does.
    func contextValue<Value>(of attribute: Attribute<Value>, for consumer: UInt32) -> Value {
        if consumer == evaluatingNode || consumer == Graph.noNode { return value(of: attribute) }
        requireDirectReader(consumer)
        let result = withoutUpdate { value(of: attribute) }
        recordExternalRead(of: attribute.id.index, by: consumer)
        return result
    }

    /// Records the edge `source -> reader` for a reader that is not the node that is evaluating (`input_value_ref_slow` →
    /// `add_input`). Native marks the edge used (bit `0x10`) and returns its changed bit `0x8`; both last until the reader's next
    /// run ends, which is the current run when the reader's body is active in an upper frame (`UpdateStack::update`).
    ///
    /// - A new edge starts changed only if the reader is dirty at that moment (native copies the reader's dirty bit into the
    ///   edge), both for the next run (`forcedChanged`) and for the rest of a run already under way (`changed`).
    /// - An existing edge is kept for the reader's next prune (D-N2); its version and changed state are left alone.
    /// - The result is the edge's changed state: `changed` during an active run of the reader (its own read may already have
    ///   moved `seenVersion`; D-N3), or a source moved since the version it saw / a flag for the next run.
    ///
    /// Between runs `changed` is false (`finishRun` clears it), so it only counts while the reader's run is under way.
    /// `unprefetched` (option bit `1`) is stored in the edge as native `add_input` does. Returns `nil` when the reader is not a rule and
    /// no edge exists.
    @discardableResult
    func recordExternalRead(of source: UInt32, by reader: UInt32, unprefetched: Bool = false) -> Bool? {
        let r = Int(reader)
        guard table.state[r] & NodeState.isRule != 0 else { return nil }
        let newEdgeIndex = recordRead(of: source, by: reader, keepForNextPrune: true, unprefetched: unprefetched)
        // Native `add_input` calls `reset_update` when the reader is on an update stack: every stack entry of the reader
        // restarts its input scan from the first edge, so the new edge is seen even if it sorts before the cursor.
        if newEdgeIndex != nil, table.state[r] & NodeState.evaluating != 0 {
            let s = storage
            for f in s.frames.indices where s.frames[f].node == reader && s.frames[f].next > 0 { s.frames[f].next = 0 }
        }
        if let position = newEdgeIndex {
            let dirty = table.state[r] & NodeState.dirty != 0
            table.inputs[r][position].forcedChanged = dirty
            table.inputs[r][position].changed = dirty
        }
        let edges = table.inputs[r]
        var low = 0, high = edges.count
        while low < high {
            let mid = (low + high) >> 1
            let midSource = edges[mid].source
            if midSource == source {
                if newEdgeIndex == nil { table.inputs[r][mid].keepForNextPrune = true }
                let edge = edges[mid]
                let versionChanged: Bool
                if table.versions[Int(source)] != edge.seenVersion {
                    if edgeComparators[reader]?[source] != nil || hasOffsetInChain(source) {
                        versionChanged = stickyChangedEdges[reader]?.contains(source) == true
                    } else {
                        versionChanged = true
                    }
                } else {
                    versionChanged = false
                }
                return edge.changed || versionChanged || edge.forcedChanged
            }
            if midSource < source { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    /// Records that the running rule read `source`. Edges are kept sorted by ascending `source` index; edges not
    /// marked `read` when the rule ends are pruned by `pruneEdges(of:)`.
    @usableFromInline func recordRead(of source: UInt32) {
        recordRead(of: source, by: evaluatingNode)
    }

    @discardableResult
    @usableFromInline func recordRead(of source: UInt32, by consumerNode: UInt32,
                                     keepForNextPrune: Bool = false, unprefetched: Bool = false) -> Int? {
        let consumer = Int(consumerNode)
        precondition(source != consumerNode, "a rule cannot read itself")
        guard let low = table.markRead(of: source, by: consumer, unprefetched: unprefetched,
                                        advancesVersion: consumerNode == evaluatingNode) else { return nil }
        let version = table.versions[Int(source)]

        // New edge, appended or inserted in the middle: the same bookkeeping for both. The reader is always
        // `consumerNode` (outside a rule `evaluatingNode` is `noNode`), and `positionInOutputs` is where it sits in
        // the source's output list. [O] verified against get-input-value-dup-prune; [?] mid-list insertion has no
        // native probe of its own.
        reserveNativeEdgeRoom(from: source, to: consumerNode)
        table.outputs[Int(source)].append(consumerNode)
        let position = UInt32(table.outputs[Int(source)].count - 1)
        let edge = InputEdge(source: source, seenVersion: version, keepForNextPrune: keepForNextPrune,
                             positionInOutputs: position, unprefetched: unprefetched)
        table.addInput(edge, at: low, of: consumer)
        if subgraphs.context(of: table.owner(at: consumerNode)) != subgraphs.context(of: table.owner(at: source)) {
            table.state[consumer] |= NodeState.hasCrossContextInput
        }
        return low
    }

    /// The room a new edge takes in the pages of the graph, which moves the native identifier of the nodes made after it. Native
    /// `AG::Graph::add_input` (15.8.3 `0x1b1a560d0`) grows the reader's input vector in the reader's subgraph (`vector<InputEdge>::reserve_slow`,
    /// 5 bytes an edge, no alignment) and then `add_input_dependencies` grows the source's output vector in the source's subgraph
    /// (`vector<OutputEdge>::reserve_slow`, 4 bytes an edge, aligned to 4); a vector holds 2 edges first and doubles when full, and never
    /// shrinks [O]. An indirect node has no vector of its own: native records the edge on the node it resolves to, which the edges of this
    /// engine name only through the indirect node, so that side is not counted [?].
    func reserveNativeEdgeRoom(from source: UInt32, to consumer: UInt32) {
        let c = Int(consumer), s = Int(source)
        if table.state[c] & NodeState.indirect == 0, Int32(table.inputs[c].count) == table.edgeBlocks[c].input.size / 5 {
            let capacity = max(2, table.edgeBlocks[c].input.size / 5 * 2)
            subgraphs.reallocEdgeBlock(of: table.owner(at: consumer), block: &table.edgeBlocks[c].input, newSize: capacity * 5, align: 1)
        }
        if table.state[s] & NodeState.indirect == 0, Int32(table.outputs[s].count) == table.edgeBlocks[s].output.size / 4 {
            let capacity = max(2, table.edgeBlocks[s].output.size / 4 * 2)
            subgraphs.reallocEdgeBlock(of: table.owner(at: source), block: &table.edgeBlocks[s].output, newSize: capacity * 4, align: 4)
        }
    }

    /// Removes the edges that the rule did not read in its last run (mark-and-sweep preserving ascending `source` order).
    func pruneEdges(of node: UInt32) {
        if !stickyChangedEdges.isEmpty { stickyChangedEdges.removeValue(forKey: node) }
        let n = Int(node)
        if table.keepAllInputsIfAllRead(of: n) { return }
        let count = table.inputs[n].count
        var writeIndex = 0
        for readIndex in 0..<count {
            let edge = table.inputs[n][readIndex]
            if edge.read {
                var kept = edge
                kept.finishRun()
                table.inputs[n][writeIndex] = kept
                writeIndex += 1
            } else {
                edgeComparators[node]?.removeValue(forKey: edge.source)
                removeOutput(node, from: edge.source, at: edge.positionInOutputs)
            }
        }
        if writeIndex < count {
            table.inputs[n].removeSubrange(writeIndex..<count)
        }
    }

    /// Scans the inputs of `node` starting at `start` when the graph has partial comparators or offset ranges.
    /// Out-of-line so `update(_:)` keeps a small Debug stack frame for nested synchronous closure rules.
    @inline(never)
    private func scanInputsWithComparators(node: UInt32, from start: Int, mustRun: inout Bool) -> Int {
        let s = storage
        let n = Int(node)
        var i = start
        while i < s.table.inputs[n].count {
            let edge = s.table.inputs[n][i]
            let source = Int(edge.source)
            if s.table.state[source] & NodeState.dirty != 0 {
                if Graph.isSkippedInput(s.table, s.subgraphs, edge.source) {
                    mustRun = true
                    i += 1
                    continue
                }
                if edge.checksBeforePrefetch || !edge.prefetchesSource {
                    let sourceTrulyDirty = s.table.state[source] & NodeState.indirect == 0
                        || indirectChainHasDirtySourceOrDependency(edge.source)
                    if edge.checksBeforePrefetch && sourceTrulyDirty { mustRun = true }
                    if !edge.prefetchesSource && sourceTrulyDirty {
                        mustRun = true
                        i += 1
                        continue
                    }
                }
                return i
            }
            if edge.forcedChanged { mustRun = true }
            if s.table.versions[source] != edge.seenVersion {
                if s.edgeComparators[node]?[edge.source] != nil || hasOffsetInChain(edge.source) {
                    if s.stickyChangedEdges[node]?.contains(edge.source) == true {
                        mustRun = true
                    } else {
                        s.table.inputs[n][i].seenVersion = s.table.versions[source]
                    }
                } else {
                    mustRun = true
                }
            }
            i += 1
        }
        return i
    }

    /// Removes `dependent` from the output list of `source` at the given position (swap with the last: the list has
    /// no order). The position must be the position of `dependent` in `outputs[source]`, as recorded in the edge's
    /// `positionInOutputs`. O(1) instead of O(degree).
    func removeOutput(_ dependent: UInt32, from source: UInt32, at position: UInt32) {
        let s = Int(source)
        let p = Int(position)
        guard p < table.outputs[s].count else { return }
        let last = table.outputs[s].count - 1
        if p != last {
            let movedNode = table.outputs[s][last]
            table.outputs[s][p] = movedNode
            // Keep the moved node's edge position up to date.
            updatePositionInOutputs(movedNode, from: source, to: UInt32(p))
        }
        table.outputs[s].removeLast()
        parkCachedNodeIfUnreferenced(source)
    }

    /// Finds the edge of `node` that reads `source` and updates its `positionInOutputs` to `position`.
    /// O(log(number of inputs of `node`)).
    @inline(__always)
    func updatePositionInOutputs(_ node: UInt32, from source: UInt32, to position: UInt32) {
        let n = Int(node)
        var low = 0, high = table.inputs[n].count
        while low < high {
            let mid = (low + high) >> 1
            let midSource = table.inputs[n][mid].source
            if midSource == source {
                table.inputs[n][mid].positionInOutputs = position
                return
            }
            if midSource < source { low = mid + 1 } else { high = mid }
        }
    }
}


extension Graph {
    /// An input that has no value yet and whose subgraph waits to be invalidated is not brought up to date when the rule that reads it is verified:
    /// native counts it as changed (fuzzer seeds 76354 and 127117). One that has a value is still updated (seed 1258).
    @inline(__always)
    static func isSkippedInput(_ table: NodeTable, _ subgraphs: SubgraphTable, _ source: UInt32) -> Bool {
        table.state[Int(source)] & NodeState.hasValue == 0 && subgraphs.isFalling(index: table.owner(at: source))
    }
}
