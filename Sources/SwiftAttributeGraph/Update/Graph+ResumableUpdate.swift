extension Graph {
    /// Advances a resumable frame after its old inputs, or its requested input, have been brought up to date.
    func advanceResumable(top: Int, firstStep: Bool) {
        let node = frames[top].node
        let n = Int(node)
        // The first step starts the edges as a closure rule's run does: an edge kept for this evaluation (an external read made
        // before it began, or an edge read in a cancelled evaluation) counts as read, so it is pruned only if the next one skips it.
        if firstStep { table.beginRun(of: n) }

        let previousNode = evaluatingNode
        let previousSubgraph = storage.activeSubgraph
        let previouslyResuming = isResumingStep
        let previousGraph = ThreadLocalGraph.install(self)
        evaluatingNode = node
        let owner = table.owner(at: node)
        let active = currentSubgraph
        if !subgraphs.isLive(active) || subgraphs.isFalling(index: active.index) {
            storage.activeSubgraph = subgraphForCreating(in: owner)
        }
        if frames[top].waiting != Graph.noNode { recordRead(of: frames[top].waiting) }
        isResumingStep = true
        let id = AttributeID(index: node, generation: table.generations[n])
        storage.runningBodies.append(node)
        storage.runningBodyCount &+= 1
        let outcome = table.box(at: node).resume(in: self, node: id, firstStep: firstStep)
        storage.runningBodyCount &-= 1
        storage.runningBodies.removeLast()
        isResumingStep = previouslyResuming
        evaluatingNode = previousNode
        storage.activeSubgraph = previousSubgraph
        _ = ThreadLocalGraph.install(previousGraph)

        if frames[top].isCancelled {
            cancelResumableEvaluation(of: n)
            frames.removeLast()
            return
        }

        switch outcome.step {
        case .needsInput(let attribute):
            precondition(table.isLive(attribute.id), "needsInput: the attribute is dead")
            let source = attribute.id.index
            precondition(table.state[Int(source)] & NodeState.dirty != 0,
                         "needsInput requires a dirty input; poll a ready value instead")
            frames[top].next = -1
            frames[top].waiting = source
            push(source)
        case .finished:
            recalculationCount &+= 1
            pruneEdges(of: node)
            table.state[n] = (table.state[n] & ~(NodeState.dirty | NodeState.evaluating | NodeState.pending))
                | NodeState.hasValue
            if outcome.changed {
                globalVersion &+= 1
                changeCount &+= 1
                table.versions[n] &+= 1
                markChangedEdges(of: node)
            } else {
                for dependent in table.outputs[n] {
                    let dep = Int(dependent)
                    if table.state[dep] & NodeState.dirty != 0,
                       table.state[dep] & (NodeState.pending | NodeState.stateful) == 0,
                       table.inputs[dep].count == 1,
                       table.inputs[dep][0].source == node,
                       table.inputs[dep][0].seenVersion == table.versions[n] {
                        table.state[dep] &= ~NodeState.dirty
                    }
                }
            }
            settleStaysDirty(node)
            frames.removeLast()
        }
    }

    /// Ends a cancelled resumable evaluation, from a step or while it is suspended: the rule keeps its confirmed value and stays dirty
    /// and pending, so the next read runs it again. Its edges are kept for the retry as the cancelled path of `run(_:)` keeps them:
    /// a changed edge sees a version that differs from the current one, and an edge read in the cancelled evaluation counts as read in
    /// the next one.
    func cancelResumableEvaluation(of n: Int) {
        let versions = table.versions
        table.inputs[n].withUnsafeMutableBufferPointer { edges in
            for i in edges.indices {
                if edges[i].changed { edges[i].seenVersion = versions[Int(edges[i].source)] &- 1 }
                if edges[i].read { edges[i].keepForNextPrune = true }
            }
        }
        table.state[n] = (table.state[n] & ~NodeState.evaluating) | NodeState.dirty | NodeState.pending
    }
}
