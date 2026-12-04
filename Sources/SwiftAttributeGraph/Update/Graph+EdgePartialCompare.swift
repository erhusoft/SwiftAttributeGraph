extension Graph {
    /// Reads `attribute` inside a rule and registers a typed partial comparator on the resulting input edge.
    ///
    /// - Note: This is a Swift-typed adaptation without a direct native analogue (native `AttributeGraph` only compares
    ///   raw `(offset, size)` ranges on `IndirectNode` edges).
    ///
    /// When `attribute` is written later, the comparator runs during propagation (`setValue`) while both old and new
    /// values are known. If the projected slice changed, the edge is marked sticky-changed until the consumer's next
    /// update processes it; subsequent writes before that update do not clear the sticky bit.
    public func read<Value, Projected>(
        _ attribute: Attribute<Value>,
        project: @escaping (Value) -> Projected,
        isEqual: @escaping (Projected, Projected) -> Bool
    ) -> Projected {
        assertOwnThread()
        let current = value(of: attribute)
        if evaluatingNode != Graph.noNode {
            let consumer = evaluatingNode
            let source = attribute.id.index
            stickyChangedEdges[consumer]?.remove(source)
            edgeComparators[consumer, default: [:]][source] = { oldAny, newAny in
                guard let oldVal = oldAny as? Value, let newVal = newAny as? Value else { return false }
                return isEqual(project(oldVal), project(newVal))
            }
        }
        return project(current)
    }

    /// Reads `attribute` inside a rule and registers an `Equatable` partial comparator on the resulting input edge.
    public func read<Value, Projected: Equatable>(
        _ attribute: Attribute<Value>,
        project: @escaping (Value) -> Projected
    ) -> Projected {
        read(attribute, project: project, isEqual: ==)
    }

    func hasOffsetInChain(_ node: UInt32) -> Bool {
        hasRangeNodes && (rangeOf(node) != nil || indirectsWithOffsetInChain.contains(node))
    }

    /// Whether the graph has a node that compares a range: an offset attribute or an indirect that stated its size.
    var hasRangeNodes: Bool { !offsetIndirects.isEmpty || !indirectRanges.isEmpty }

    /// The `(accumulated offset, size)` range that `node` compares for the edges of its readers, if it has one.
    func rangeOf(_ node: UInt32) -> (offset: Int, size: Int)? { offsetIndirects[node] ?? indirectRanges[node] }

    /// The byte offset of the value that `id` projects inside its terminal source: the accumulated offset of the nearest node in the
    /// chain that has a range (native stores it in every indirect node, `add_indirect_attribute`).
    func accumulatedOffset(of id: AttributeID) -> Int {
        var current = id
        while table.isLive(current), table.state[Int(current.index)] & NodeState.indirect != 0 {
            if let range = rangeOf(current.index) { return range.offset }
            guard let box = table.box(at: current.index) as? AnyIndirectNode else { return 0 }
            current = box.source
        }
        return 0
    }

    /// Records the size an indirect stated. A node whose range covers the whole terminal value from its start, over a chain with no range,
    /// compares the same as one without a size, so it is not registered (the common `IndirectAttribute(source:)` costs nothing).
    func registerDeclaredSize(_ size: Int, of node: UInt32, over source: AttributeID) {
        let offset = accumulatedOffset(of: source)
        let chainHasRange = rangeOf(source.index) != nil || indirectsWithOffsetInChain.contains(source.index)
        if !chainHasRange && offset == 0 {
            // Only now is the terminal needed (walking a long chain on every creation would be quadratic).
            let terminalSize = resolveTerminalLiveNode(source).map { table.box(at: $0).valueByteSize } ?? 0
            guard size < terminalSize else { return }
        }
        indirectRanges[node] = (offset, size)
        indirectsWithOffsetInChain.insert(node)
    }

    /// Whether some edge of the graph is compared partially (a typed edge comparator or a range node). When not,
    /// writes skip the partial-compare pass and the old value is not even boxed.
    var hasPartialEdgeComparison: Bool { !edgeComparators.isEmpty || hasRangeNodes }

    /// Marks sticky the edges whose reader must run after `source` stored `newValue`, as native `mark_changed` (`0x1b1a4d4dc`) does: the
    /// walk crosses indirect nodes, and each reader edge is judged by the node it points to: a node with a range compares that range
    /// with the layout of the source's type (`compare_edge_values`, `0x1b1a65b44`; ``NodeType/rangeEqual(_:_:offset:size:)``), a typed
    /// comparator compares its projection, and an indirect in a chain with ranges that has none counts as changed.
    func evaluateEdgeComparators(for source: UInt32, oldValue: Any, newValue: Any) {
        // With no comparator and no range node every step below finds nothing to compare: skip the walk.
        guard hasPartialEdgeComparison else { return }
        var queue: [UInt32] = [source]
        var visited: Set<UInt32> = [source]
        var newlySticky: [UInt32] = []
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for dependent in table.outputs[Int(current)] {
                if table.state[Int(dependent)] & NodeState.indirect != 0 {
                    if visited.insert(dependent).inserted { queue.append(dependent) }
                    continue
                }
                if stickyChangedEdges[dependent]?.contains(current) == true { continue }
                let equal: Bool
                if let range = rangeOf(current) {
                    equal = offsetRangeEqual(source: source, through: current, oldValue: oldValue, newValue: newValue, range: range)
                } else if let comparator = edgeComparators[dependent]?[current] {
                    equal = comparator(oldValue, newValue)
                } else if indirectsWithOffsetInChain.contains(current) {
                    equal = false
                } else {
                    continue
                }
                if !equal {
                    stickyChangedEdges[dependent, default: []].insert(current)
                    newlySticky.append(dependent)
                }
            }
        }
        if !newlySticky.isEmpty {
            markDirty(roots: newlySticky)
        }
    }

    /// Whether the range of the node `through` (an offset or an indirect with a size) is equal in two values of `source`, the node written:
    /// with the layout of the source's type in its native mode (``NodeType/rangeEqual(_:_:offset:size:)``), or, for an offset whose source
    /// has a policy of the engine's own, the member compared with that policy (``Graph/registerMemberComparison(of:at:as:)``).
    func offsetRangeEqual(source: UInt32, through node: UInt32, oldValue: Any, newValue: Any,
                          range: (offset: Int, size: Int)) -> Bool {
        if !offsetMemberComparators.isEmpty, let compare = offsetMemberComparators[node] { return compare(oldValue, newValue) }
        return table.box(at: source).rangeEqual(oldValue, newValue, offset: range.offset, size: range.size)
    }

    /// Propagates an indirect source redirection (`setSource`): native `indirect_attribute_set` (`0x1b1a55ad8`) calls
    /// `mark_changed` with a null type, so offset/range edges are always marked sticky-changed; Swift-only
    /// `edgeComparators` (`Graph.read(_:project:)`) still compare `oldValue` against `newValue` when both are known.
    func evaluateRedirectComparators(for source: UInt32, oldValue: Any?, newValue: Any?) {
        guard hasPartialEdgeComparison else { return }
        var queue: [UInt32] = [source]
        var visited: Set<UInt32> = [source]
        var newlySticky: [UInt32] = []
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for dependent in table.outputs[Int(current)] {
                if table.state[Int(dependent)] & NodeState.indirect != 0 {
                    if visited.insert(dependent).inserted { queue.append(dependent) }
                    continue
                }
                if stickyChangedEdges[dependent]?.contains(current) == true { continue }
                let changed: Bool
                if hasOffsetInChain(current) {
                    changed = true
                } else if let comparator = edgeComparators[dependent]?[current] {
                    if let oldValue, let newValue {
                        changed = !comparator(oldValue, newValue)
                    } else {
                        changed = true
                    }
                } else {
                    continue
                }
                if changed {
                    stickyChangedEdges[dependent, default: []].insert(current)
                    newlySticky.append(dependent)
                }
            }
        }
        if !newlySticky.isEmpty {
            markDirty(roots: newlySticky)
        }
    }

    func markStickyEdgesThroughIndirects(from source: UInt32) {
        guard hasPartialEdgeComparison else { return }
        var queue: [UInt32] = [source]
        var visited: Set<UInt32> = [source]
        var newlySticky: [UInt32] = []
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for dependent in table.outputs[Int(current)] {
                if table.state[Int(dependent)] & NodeState.indirect != 0 {
                    if visited.insert(dependent).inserted {
                        queue.append(dependent)
                    }
                    continue
                }
                if edgeComparators[dependent]?[current] != nil || hasOffsetInChain(current) {
                    if stickyChangedEdges[dependent, default: []].insert(current).inserted {
                        newlySticky.append(dependent)
                    }
                }
            }
        }
        if !newlySticky.isEmpty {
            markDirty(roots: newlySticky)
        }
    }
}
