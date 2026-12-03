extension Graph {
    /// Makes `attribute1` depend on `attribute2` as if it had read it (`AGGraphAddInput` in native AttributeGraph).
    /// Changing `attribute2` then dirties `attribute1`. The edge is an ordinary read: the next run of `attribute1` drops
    /// it unless the rule reads `attribute2` again.
    public func addInput<Value1, Value2>(_ attribute1: Attribute<Value1>, _ attribute2: Attribute<Value2>) {
        addInput(attribute1.erased, attribute2.erased)
    }

    /// The untyped form of ``addInput(_:_:)-(Attribute<Value1>,Attribute<Value2>)``.
    public func addInput(_ attribute1: AnyAttribute, _ attribute2: AnyAttribute) {
        addInput(attribute1, attribute2, options: [])
    }

    func addInput(_ attribute1: AnyAttribute, _ attribute2: AnyAttribute, options: AGInputOptions) {
        assertOwnThread()
        precondition(
            attribute1.id.graphTag == attribute2.id.graphTag,
            "attribute references can't cross graph namespaces"
        )
        precondition(table.isLive(attribute1.id), "attribute being read has no value: \(attribute1.id.rawValue)")
        precondition(table.isLive(attribute2.id), "reading from invalid source attribute: \(attribute2.id.rawValue)")
        precondition(attribute1.id != attribute2.id, "cyclic edge: \(attribute2.id.rawValue) -> \(attribute1.id.rawValue)")
        // An edge that already exists is left as it is: adding it again reads nothing, so the version the rule saw must not move (fuzzer seed
        // 19905: the rule would have kept a stale value).
        // Native creates the new edge flagged as changed when the node is dirty at that moment (decompiled `Graph::add_input`; fuzzer seeds 202062,
        // 208568, 220406 and `ver24`): a stateful rule then sees the source as changed through `changedValue`.
        let consumer = Int(attribute1.id.index)
        precondition(
            table.state[consumer] & NodeState.indirect == 0 && !table.box(at: attribute1.id.index).isOffsetAttribute,
            "addInput: non-direct attribute id"
        )
        let unprefetched = options.contains(.unprefetched)
        if let position = table.inputs[consumer].firstIndex(where: { $0.source == attribute2.id.index }) {
            table.inputs[consumer][position].addOption(unprefetched: unprefetched)
            if table.state[consumer] & NodeState.dirty != 0 { table.inputs[consumer][position].forcedChanged = true }
            return
        }
        recordRead(of: attribute2.id.index, by: attribute1.id.index, unprefetched: unprefetched)
        if table.state[consumer] & NodeState.dirty != 0,
           let position = table.inputs[consumer].firstIndex(where: { $0.source == attribute2.id.index }) {
            table.inputs[consumer][position].forcedChanged = true
        }
    }
}
