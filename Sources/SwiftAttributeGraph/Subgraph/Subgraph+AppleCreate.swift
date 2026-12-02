/// Apple's `AGSubgraphRef.init(graph:)`: a subgraph in `graph`'s context with no visible parent (`_AGSubgraphCreate` ->
/// `_AGSubgraphCreate2` -> `AG::Subgraph::Subgraph`, independent of `Subgraph.current`).
extension Subgraph {
    /// Creates a subgraph in `graph`'s context with no parent.
    public init(graph: Graph) {
        self = graph.makeSubgraph(parent: graph.rootSubgraph, context: graph.currentContext.subgraphContext)
    }
}
