extension Graph {
    /// The state bits of `attribute` (`AGAttribute.valueState` in native AttributeGraph). Only the bits in
    /// ``ValueState`` are reported.
    @available(*, deprecated, message: "Use the Apple-named accessor on the attribute instead: `attribute.valueState`.")
    public func valueState<Value>(of attribute: Attribute<Value>) -> ValueState {
        valueStateImpl(of: attribute.erased)
    }

    /// The state bits of `attribute` (`AnyAttribute.valueState` in native AttributeGraph).
    @available(*, deprecated, message: "Use the Apple-named accessor on the attribute instead: `attribute.valueState`.")
    public func valueState(of attribute: AnyAttribute) -> ValueState {
        valueStateImpl(of: attribute)
    }

    /// The implementation behind ``valueState(of:)``, shared with `Attribute.valueState` (not deprecated).
    func valueStateImpl(of attribute: AnyAttribute) -> ValueState {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "valueState(of:): the attribute is dead")
        // An indirect attribute reports the state of the attribute it ends at, as native does (`ver34`, case 4d): `value_state` resolves
        // through every indirect node, offset projections included, down to the terminal node.
        var terminal = attribute.id
        while table.state[Int(terminal.index)] & NodeState.indirect != 0,
              let box = table.box(at: terminal.index) as? AnyIndirectNode { terminal = box.source }
        let index = Int(terminal.index)
        let state = table.state[index]
        var result: ValueState = []
        if state & NodeState.dirty != 0 { result.insert(.dirty) }
        if state & NodeState.pending != 0 { result.insert(.pending) }
        if state & NodeState.hasValue != 0 { result.insert(.valueExists) }
        if state & NodeState.selfModified != 0 { result.insert(.selfModified) }
        var raw = result.rawValue
        if state & NodeState.propagatedMainThread != 0 { raw |= 0x10 }
        if state & NodeState.requiresMainThread != 0 { raw |= 0x40 }
        if let box = table.boxes[index] {
            // Native reports, next to the documented bits, 0x10 and 0x40 for a body whose type has the `mainThread` flag (`value_state`
            // reads two bits that `add_attribute` copies from the type flags), a rule that has not run as dirty and pending, and an
            // input made with no value as dirty and pending for good (`ver33`).
            if box.bodyTypeFlags.contains(.mainThread) { raw |= 0x50 }
            if !box.isInput, raw & ValueState.valueExists.rawValue == 0, raw & ValueState.dirty.rawValue != 0 {
                raw |= ValueState.pending.rawValue
            }
            if box.madeWithNoValue { raw |= ValueState.dirty.rawValue | ValueState.pending.rawValue }
        }
        return ValueState(rawValue: raw)
    }
}
