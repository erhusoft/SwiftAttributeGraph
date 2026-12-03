#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(WinSDK)
import WinSDK
#endif

extension Graph {
    /// Native `mark_changed` (`0x1b1a4d318` / `0x1b1a4d4dc`) sets the changed bit `0x8` on the edge of each reader of a
    /// node whose value was stored, walking through indirect nodes; the bit lasts until the reader's run ends. Here only a reader whose
    /// body is running needs it: a reader that has not begun its run sees the change through the version its edge saw.
    /// The marked edge also takes the current version, so the next run does not see the change again (native clears `0x8` when the run
    /// ends; a cancelled run makes the version differ again in `run(_:)`, as native keeps the bit).
    /// An edge to a node with a range is marked only if that range changed (`compare_edge_values`, `0x1b1a65b44`); with no old value (a
    /// redirection, a first value) every edge counts as changed, as native passes no type.
    ///
    /// Without this a reader running when its source changed saw the change one run late, or not at all after reading the source again
    /// (D-L3; `ChangedWhileRunningTests`).
    @inline(__always)
    func markChangedEdges(of node: UInt32) {
        if storage.runningBodyCount == 0 { return }
        markChangedEdgesOfRunningBodies(of: node, oldValue: nil, newValue: nil)
    }

    /// The same, with the old and new value for the edges that compare a part of it. Kept apart: building and destroying the two empty
    /// existentials on the path of every write cost ~12 ns, also with no rule running [O].
    @inline(__always)
    func markChangedEdges(of node: UInt32, oldValue: Any?, newValue: Any?) {
        if storage.runningBodyCount == 0 { return }
        markChangedEdgesOfRunningBodies(of: node, oldValue: oldValue, newValue: newValue)
    }

    @inline(never)
    private func markChangedEdgesOfRunningBodies(of node: UInt32, oldValue: Any?, newValue: Any?) {
        let s = storage
        // With no indirect node an edge from `node` can only be direct: look it up in each running body (a few), not in `node`'s readers.
        if s.table.liveIndirectCount == 0 {
            for body in s.runningBodies { markEdge(of: body, from: node, oldValue: oldValue, newValue: newValue) }
            return
        }
        // The nodes reached are few (a node and the indirects over it): the walk list doubles as the visited set.
        var queue = s.markWalk
        s.markWalk = []
        queue.removeAll(keepingCapacity: true)
        queue.append(node)
        defer { s.markWalk = queue }
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for reader in s.table.outputs[Int(current)] {
                if s.table.state[Int(reader)] & NodeState.indirect != 0 {
                    if !queue.contains(reader) {
                        queue.append(reader)
                        // Native keeps no value in an indirect node: its reader sees the change once. The indirect's version moves now
                        // instead of when it is next brought up to date, so the change is not seen again in the reader's next run.
                        if let box = s.table.box(at: reader) as? AnyIndirectNode, box.source.index == current,
                           !box.sourceRedirected, box.sourceSeenVersion != s.table.versions[Int(current)] {
                            box.sourceSeenVersion = s.table.versions[Int(current)]
                            s.globalVersion &+= 1
                            s.table.versions[Int(reader)] &+= 1
                        }
                    }
                    continue
                }
                if s.runningBodies.contains(reader) { markEdge(of: reader, from: current, oldValue: oldValue, newValue: newValue) }
            }
        }
    }

    private func markEdge(of reader: UInt32, from source: UInt32, oldValue: Any?, newValue: Any?) {
        let r = Int(reader)
        var low = 0, high = table.inputs[r].count
        while low < high {
            let mid = (low + high) >> 1
            let midSource = table.inputs[r][mid].source
            if midSource == source {
                if let oldValue, let newValue, edgePartEqual(reader: reader, source: source, oldValue: oldValue, newValue: newValue) { return }
                table.inputs[r][mid].changed = true
                table.inputs[r][mid].seenVersion = table.versions[Int(source)]
                return
            }
            if midSource < source { low = mid + 1 } else { high = mid }
        }
    }

    private func edgePartEqual(reader: UInt32, source: UInt32, oldValue: Any, newValue: Any) -> Bool {
        if let range = rangeOf(source) { return rangeBytesEqual(oldValue, newValue, offset: range.offset, size: range.size) }
        if let comparator = edgeComparators[reader]?[source] { return comparator(oldValue, newValue) }
        return false
    }

    /// The bytes `[offset, offset + size)` of two values of one type compared in place (`compare_partial`), with the rules of
    /// `compareOffsetRange`: size 0 is equal; the whole value, or a range outside it, counts as changed.
    private func rangeBytesEqual(_ oldValue: Any, _ newValue: Any, offset: Int, size: Int) -> Bool {
        if size == 0 { return true }
        func open<T>(_ old: T) -> Bool {
            guard let new = newValue as? T else { return false }
            let full = MemoryLayout<T>.size
            if (offset == 0 && size == full) || offset + size > full { return false }
            return withUnsafeBytes(of: old) { o in withUnsafeBytes(of: new) { n in
                memcmp(o.baseAddress! + offset, n.baseAddress! + offset, size) == 0
            } }
        }
        return _openExistential(oldValue, do: open)
    }
}
