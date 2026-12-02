extension Attribute {
    /// Brings the attribute up to date now unless the graph's deadline has passed, so a dirty rule runs here and
    /// the next read does not run it again (`AGGraphPrefetchValue`, `prefetchValue()` in native AttributeGraph).
    public func prefetchValue() {
        let graph = self.graph
        graph.assertOwnThread()
        if graph.hasDeadlinePassed { return }
        graph.prefetchValue(of: erased)
    }
}
