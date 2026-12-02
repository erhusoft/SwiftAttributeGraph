extension Attribute {
    /// The value and its flags (`AGAttribute.valueAndFlags` in native AttributeGraph). The `changed` flag is the one
    /// ``changedValue(options:)`` reports; outside a rule the flags are empty.
    public func valueAndFlags(options: AGValueOptions = []) -> (value: Value, flags: AGChangedValueFlags) {
        let graph = self.graph
        return graph.valueAndFlags(of: self, for: graph.evaluatingNode, options: options)
    }
}
