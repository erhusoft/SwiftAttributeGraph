/// Cancels a notice registered with ``Graph/observe(_:onInvalidate:)-(Subgraph,_)``.
public final class SubgraphObservationToken {
    private weak var graph: Graph?
    private let subgraph: SubgraphID
    let id: Int

    init(graph: Graph, subgraph: SubgraphID, id: Int) {
        self.graph = graph
        self.subgraph = subgraph
        self.id = id
    }

    /// Stops the notice. Calling it twice, or after the subgraph died, does nothing.
    public func cancel() {
        guard let graph, graph.subgraphs.isLive(subgraph) else { return }
        graph.subgraphObservers[subgraph.index]?.removeAll { $0.id == id }
        if graph.subgraphObservers[subgraph.index]?.isEmpty ?? false { graph.subgraphObservers[subgraph.index] = nil }
    }
}

extension Graph {
    /// Calls `onInvalidate` once, when the subgraph is about to be freed (because it or an ancestor was invalidated).
    ///
    /// The notice comes before anything is freed, so the callback can still read what the subgraph owns. For several
    /// subgraphs invalidated together, parents are notified before their children and children are visited in reverse
    /// creation order (matching native AttributeGraph). If the invalidation was asked for from inside a rule or during
    /// `withoutSubgraphInvalidation`, the notices are delivered when the outermost scope ends, never inside it.
    @discardableResult
    public func observe(_ subgraph: Subgraph, onInvalidate: @escaping () -> Void) -> SubgraphObservationToken {
        assertOwnThread()
        precondition(subgraphs.isLive(subgraph.id), "observe: the subgraph was invalidated")
        let id = nextObserverID
        nextObserverID += 1
        // Native keeps the observers of a subgraph in a block of 24 bytes taken from its first page when the first one is added (`ver37`).
        if subgraphObservers[subgraph.id.index] == nil { _ = subgraphs.allocateInZone(of: subgraph.id.index, size: 24, alignment: 8) }
        subgraphObservers[subgraph.id.index, default: []].append(Observer(id: id, callback: onInvalidate))
        return SubgraphObservationToken(graph: self, subgraph: subgraph.id, id: id)
    }

    /// Frees the subgraph, every subgraph below it and every attribute they own. The root cannot be invalidated.
    ///
    /// Called outside a rule, it frees them before returning, after telling the observers (see
    /// ``observe(_:onInvalidate:)-(Subgraph,_)``). Called from inside a rule, or from a notice, it marks the subgraphs as
    /// *falling*: nothing can be created in them, `isValid` and `WeakAttribute` report them as invalidated immediately,
    /// direct `Attribute` handles stay readable until the outermost update ends so the update in progress finishes
    /// coherently, and the freeing happens when the outermost update ends. Invalidating a subgraph that is already
    /// falling does nothing.
    ///
    /// Rules outside the set that read what it owned have those input edges detached, keeping their cached value until
    /// another live input dirties them (matching native AttributeGraph).
    public func invalidate(_ subgraph: Subgraph) {
        invalidate(subgraph, allowingSyntheticRoot: false)
    }

    func invalidate(_ subgraph: Subgraph, allowingSyntheticRoot: Bool) {
        withExtendedLifetime(storage) {
            assertOwnThread()
            if allowingSyntheticRoot {
                precondition(subgraph != storage.rootSubgraph, "invalidate: the root subgraph cannot be invalidated")
            } else {
                precondition(!storage.syntheticRootSubgraphs.contains(subgraph.id.index),
                             "invalidate: the root subgraph cannot be invalidated")
            }
            // Invalidating a subgraph that is already gone does nothing, as native AttributeGraph does (oracle scenario
            // `subgraph-single-observer`: the second invalidation runs no observer and does not trap).
            guard subgraphs.isLive(subgraph.id) else { return }
            if subgraphs.isFalling(index: subgraph.id.index) { return }

            // Native `AG::Subgraph::invalidate_and_delete_` unlinks the subgraph from each of its parents with `remove_child`
            // (swap-remove) before anything else, so the parents keep the swap-remove sibling order (oracle scenarios
            // `child-death-middle-then-invalidate-parent` and `child-death-first-then-invalidate-parent`).
            for parent in subgraphs.parents(of: subgraph.id.index) {
                subgraphs.removeChild(subgraph.id.index, from: parent)
            }

            if evaluatingNode != Graph.noNode || isInvalidating || deferringSubgraphInvalidationDepth > 0 {
                // Only the requested subgraph reads as invalidated until the request is delivered: its children stay valid, and dropping the
                // handle of one of them delivers the pending requests (oracle scenarios `ver14b1a` to `ver14b1d`, `ver14b2`).
                // Native `invalidate_and_delete_` only unlinks the subgraph from its parents (done above), pushes it on the pending stack and marks it;
                // the children and their other parents are touched when the request is delivered (`invalidate_now`).
                subgraphs.setFalling(index: subgraph.id.index, true)
                deferredInvalidations.append(subgraph)
                return
            }
            perform(subgraph)
            flushDeferredInvalidations()
            runCachePass()
        }
    }

    /// Defers the physical freeing and observer callbacks of any ``invalidate(_:)`` calls executed inside `body` until
    /// the outermost `withoutSubgraphInvalidation` scope (and any active evaluation) completes.
    ///
    /// Invalidated subgraphs are marked invalid (`isValid == false`) immediately, while their attributes stay alive and
    /// readable by `WeakAttribute` until `body` returns (matching `Subgraph.withoutSubgraphInvalidation` in native
    /// AttributeGraph).
    public func withoutSubgraphInvalidation<T>(_ body: () -> T) -> T {
        _ = beginDeferringSubgraphInvalidation()
        defer { endDeferringSubgraphInvalidation(wasDeferring: false) }
        return body()
    }

    /// Starts a deferral and returns whether one was already open (`AGGraphBeginDeferringSubgraphInvalidation` in native
    /// AttributeGraph). Pair it with ``endDeferringSubgraphInvalidation(wasDeferring:)``, passing the value returned here.
    public func beginDeferringSubgraphInvalidation() -> Bool {
        assertOwnThread()
        let wasDeferring = deferringSubgraphInvalidationDepth > 0
        deferringSubgraphInvalidationDepth += 1
        return wasDeferring
    }

    /// Ends a deferral begun with ``beginDeferringSubgraphInvalidation()``. The deferred work runs when the outermost
    /// deferral ends and no rule is running (`AGGraphEndDeferringSubgraphInvalidation` in native AttributeGraph).
    public func endDeferringSubgraphInvalidation(wasDeferring: Bool) {
        assertOwnThread()
        deferringSubgraphInvalidationDepth -= 1
        if !wasDeferring && deferringSubgraphInvalidationDepth == 0 && evaluatingNode == Graph.noNode && !deferredInvalidations.isEmpty {
            flushDeferredInvalidations()
        }
        if !wasDeferring { runCachePass() }
    }

    /// Runs the invalidations that were asked for while a rule was running, the most recent request first (native
    /// `Graph::invalidate_subgraphs` pops its stack; oracle scenarios `invalidate-graph-list-order` and `-live`). Called where native calls it:
    /// the end of an explicit invalidation, of `update(_:flags:)`, of `forEach`, of a deferral, and when a context is invalidated. Not when
    /// a read ends. One requested while this runs goes on the stack and is taken next.
    func flushDeferredInvalidations() {
        guard !isInvalidating, evaluatingNode == Graph.noNode, deferringSubgraphInvalidationDepth == 0 else { return }
        while let subgraph = deferredInvalidations.popLast() {
            if subgraphs.isLive(subgraph.id) { perform(subgraph) }       // an ancestor may have freed it already
        }
    }

    private func perform(_ root: Subgraph) {
        isInvalidating = true
        defer { isInvalidating = false }

        let plan = subgraphs.invalidationPlan(from: root.id.index)
        for index in plan.toInvalidate { subgraphs.setFalling(index: index, true) }
        for (p, c) in plan.detachedEdges { subgraphs.removeChild(c, from: p) }
        let order = Array(plan.toInvalidate.reversed())                 // children before parents

        // 1. The notices, with everything still alive and readable (parents before children, reverse child creation order).
        for index in order.reversed() {
            guard let callbacks = subgraphObservers.removeValue(forKey: index) else { continue }
            for observer in callbacks { observer.callback() }
        }

        // 2. Detach the owned attributes from their neighbours outside the set before any slot is freed.
        // Falling also includes separately queued invalidations; only this set is freed by this call.
        let freeing = Set(order)
        var owned: [UInt32] = []
        for index in order { owned += subgraphs.takeMembers(of: index) }
        for node in owned {
            let n = Int(node)
            for edge in table.inputs[n] where !freeing.contains(table.owner(at: edge.source)) {
                removeOutput(node, from: edge.source, at: edge.positionInOutputs)
            }
            for dependent in table.outputs[n] where !freeing.contains(table.owner(at: dependent)) {
                let dep = Int(dependent)
                table.inputs[dep].removeAll { $0.source == node }
                if table.state[dep] & NodeState.indirect != 0,
                   let indBox = table.box(at: dependent) as? AnyIndirectNode {
                    if indBox.dependency?.index == node {
                        indBox.dependency = nil
                    }
                    if indBox.source.index == node {
                        indBox.source = indBox.initialSource
                        indBox.sourceRedirected = false
                        let initial = indBox.initialSource
                        if table.isLive(initial) && !freeing.contains(table.owner(at: initial.index)) {
                            let s = Int(initial.index)
                            indBox.sourceSeenVersion = table.state[s] & NodeState.hasValue != 0 ? table.versions[s] : 0
                        }
                    }
                    rebuildIndirectEdges(for: dependent)
                    let s = Int(indBox.source.index)
                    let depDirty = indBox.dependency.map { table.isLive($0) && table.state[Int($0.index)] & NodeState.dirty != 0 } ?? false
                    let srcDirty = table.isLive(indBox.source) && !freeing.contains(table.owner(at: indBox.source.index)) && table.state[s] & NodeState.dirty != 0
                    if depDirty || srcDirty {
                        table.state[dep] |= NodeState.dirty
                    } else {
                        table.state[dep] &= ~NodeState.dirty
                    }
                }
            }
        }

        // 3. Free the attributes, then the subgraphs.
        for node in owned {
            observers[node] = nil
            edgeComparators.removeValue(forKey: node)
            stickyChangedEdges.removeValue(forKey: node)
            offsetIndirects.removeValue(forKey: node)
            indirectRanges.removeValue(forKey: node)
            offsetFieldReaders.removeValue(forKey: node)
            offsetMemberComparators.removeValue(forKey: node)
            indirectsWithOffsetInChain.remove(node)
            table.free(index: node)
        }
        for index in order {
            nodeCaches.removeValue(forKey: index)
            storage.syntheticRootSubgraphs.remove(index)
            subgraphs.release(index: index)
        }

        flushNotifications()
    }

    /// Invalidates this graph handle's context (`AGGraphInvalidate` in native AttributeGraph).
    ///
    /// Subgraphs belonging to this handle's context are invalidated while sibling shared contexts remain live.
    /// Once invalidated, subsequent operations on this handle reject with `"invalidated graph"`.
    public func invalidate() {
        assertOwnThread()
        guard !isInvalidated else { return }
        isInvalidated = true
        currentContext.invalidate()
    }
}
