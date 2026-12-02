extension Graph {
    /// Selectors of ``counter(for:)``: the 14 of `AGGraphCounterQueryType`, each checked against a native probe on
    /// macOS 15.8.3 [O] except where a case says `[?]`.
    ///
    /// Called on a ``Graph`` it answers for the graph's default context; ``GraphContext/counter(for:)`` answers for any
    /// context, so the "context" selectors differ between the contexts of a graph that has shared contexts
    /// (``Graph/makeSharedContext()``) [O].
    public enum CounterQueryType: Sendable {
        /// Live attributes that are not indirect: ``Graph/nodeCount`` minus the indirect attributes (and the offset
        /// field attributes, which are indirect). Native AttributeGraph does not count them: a rule plus an indirect
        /// attribute over it is `1` [O], also over an input, over another indirect attribute and after the subgraph is
        /// invalidated [O].
        case nodes
        /// Top-level reads of a rule attribute: a read outside any update that asks for the value of a rule, clean or
        /// not, directly or through an indirect attribute. Reading an input, or reading from inside a rule, is not a
        /// transaction [O].
        case transactions
        /// Updates started: one per top-level read that finds a dirty rule, plus one for every attribute that has no
        /// value yet and is first evaluated inside another update. Re-evaluating a dirty chain is one update, whatever
        /// its depth [O].
        case updates
        /// Value changes: every input created (with its initial value), every input write that differs, and every
        /// rule result that differs from the previous one (the first result counts) [O].
        case changes
        /// Attributes ever created, live or freed, without the indirect ones, as natively [O].
        case createdNodes
        /// Live subgraphs. The graph's root subgraph does not exist in native AttributeGraph and is not counted.
        case subgraphs
        /// Subgraphs ever created, live or freed, the root excluded.
        case createdSubgraphs
        /// Process-wide number of the graph's default context. A graph takes two consecutive numbers from one counter
        /// that starts at `1`: the graph first, its context next (`graphID` 1 and `contextID` 2 for the first graph of
        /// the process, 3 and 4 for the second). Releasing graphs, creating subgraphs or attributes does not consume or
        /// give back numbers [O]. Native `AGGraphCreateShared` adds a context that takes one more number and keeps the
        /// graph's `graphID` [O]; ``Graph/makeSharedContext()`` does the same.
        case contextID
        /// Process-wide number of the graph, always the one just before ``contextID`` [O].
        case graphID
        /// `1` while a rule of this graph is running (also in a nested rule), `0` outside any update, inside
        /// `withoutUpdate` called outside a rule, and for a graph other than the one whose rule is running [O].
        /// Native has a per-thread and a per-context variant: with a shared context, `1` only for the context whose
        /// rule is running (``GraphContext/counter(for:)``), while ``threadUpdating`` is `1` for all [O].
        case contextThreadUpdating
        /// `1` while a rule of this graph is running, `0` otherwise; see ``contextThreadUpdating`` [O].
        case threadUpdating
        /// `1` after ``Graph/setNeedsUpdate()``; a second call does not add up, reading an input or writing does not
        /// clear it, and the next top-level read of a rule (clean or not, direct or through an indirect attribute)
        /// sets it back to `0`. Raised inside a rule it stays up when that update ends [O]. Native tracks it per
        /// context as well as per graph: ``Graph/setNeedsUpdate()`` raises it for the default context only and the
        /// graph's flag for all; any top-level rule read lowers every flag, whatever its context [O].
        case contextNeedsUpdate
        /// Same as ``contextNeedsUpdate`` for the graph as a whole [O].
        case needsUpdate
        /// Updates of main-thread rules: ``updates`` plus one for each update that went through a handler of
        /// ``Graph/withMainThreadHandler(_:do:)`` [O]. Every rule made with the Swift API is a main-thread rule, from any thread,
        /// so without a handler it equals ``updates`` (oracle scenarios `h0`, `h8`, `f0` to `f7`, `c1` to `c7`).
        case mainThreadUpdates
    }

    /// The value of a counter of the graph (`AGGraphGetCounter` in native AttributeGraph).
    ///
    /// Counters only grow, except ``CounterQueryType/nodes`` and ``CounterQueryType/subgraphs``, which are the number of
    /// live attributes and subgraphs. Native values for every selector in a fresh graph, after creating attributes,
    /// after a write and a read that re-evaluates a rule, and after invalidating a subgraph are in
    /// `docs/AUDITORIA-PARIDAD-MOTOR.md`.
    public func counter(for query: CounterQueryType) -> UInt64 {
        assertOwnThread()
        precondition(!isInvalidated, "invalidated graph")
        switch query {
        case .nodes: return UInt64(table.liveCount - table.liveIndirectCount)
        case .transactions: return transactionCount
        case .updates: return updateCount
        case .changes: return changeCount
        case .createdNodes: return createdNodeCount - UInt64(table.createdIndirectCount)
        case .subgraphs: return UInt64(subgraphs.liveCount - storage.syntheticRootSubgraphs.count)
        case .createdSubgraphs: return UInt64(subgraphs.createdCount - storage.createdSyntheticRootSubgraphs)
        case .contextID: return activeContext?.contextID ?? (graphCounterID + 1)
        case .graphID: return graphCounterID
        case .threadUpdating: return frames.isEmpty ? 0 : 1
        case .contextThreadUpdating:
            guard let ctx = activeContext ?? storage.defaultContextRef else { return 0 }
            return isRunning(in: ctx) ? 1 : 0
        case .needsUpdate: return needsUpdateFlag ? 1 : 0
        case .contextNeedsUpdate:
            guard let ctx = activeContext ?? storage.defaultContextRef else { return 0 }
            return ctx.counterNeedsUpdate ? 1 : 0
        case .mainThreadUpdates: return updateCount &+ mainHandlerPasses
        }
    }
}
