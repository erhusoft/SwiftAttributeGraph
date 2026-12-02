extension Attribute {
    /// The value and whether it changed since the running rule last ran (`AGAttribute.changedValue` in native
    /// AttributeGraph). Outside a rule it is always `false`. Inside a rule the read records a dependency, as a plain
    /// read does.
    public func changedValue(options: AGValueOptions = []) -> (value: Value, changed: Bool) {
        let graph = self.graph
        return graph.changedValue(of: self, for: graph.evaluatingNode, options: options)
    }
}
