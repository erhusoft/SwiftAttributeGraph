extension Attribute {
    /// Stops the program unless the attribute is valid and, if direct, holds a value of `type` (`AGGraphVerifyType` in
    /// native AttributeGraph). For live indirect attributes, native `AGGraphVerifyType` returns immediately without
    /// checking the stored value type.
    public func verify<T>(type: T.Type) {
        let graph = self.graph
        graph.assertOwnThread()
        let box = graph.table.box(at: id.index)
        if graph.table.state[Int(id.index)] & NodeState.indirect != 0 || box.isOffsetAttribute { return }
        precondition(box is TypedNode<T>,
                     "verify(type:): the attribute does not hold a value of type \(T.self)")
    }

    /// Validates that this attribute is live and, if direct, holds a value of `Value` (`Attribute.validate()` in native
    /// AttributeGraph, tail-calling `AGGraphVerifyType`).
    public func validate() {
        verify(type: Value.self)
    }
}
