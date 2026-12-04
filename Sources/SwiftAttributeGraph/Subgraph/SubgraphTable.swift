/// Storage of the subgraphs of a graph: a slot table with generations, the list of attribute slots each one owns,
/// their invalidation context, and the DAG (parent and child adjacency lists per slot).
struct SubgraphTable {
    /// Marks "no subgraph" in legacy index helpers.
    static let none = UInt32.max
    /// Default context ID for the root subgraph and its descendants unless overridden.
    static let defaultContext: UInt32 = 1

    private(set) var generations: [UInt32] = []
    /// The graph tag in the top 16 bits of every generation of this table (see `GraphRegistry`).
    var generationBase: UInt32 = 0
    private(set) var members: [[UInt32]] = []
    private(set) var parents: [[UInt32]] = []
    /// Raw child adjacency list per slot, in link order. Entries equal to ``none`` are tombstones left by O(1)
    /// removals in ``removeChild(_:from:)`` and ``release(index:)`` so that sibling order is preserved without O(N)
    /// array shifts (`multi-observer-tree-order-and-cancel`, `subgraph-flags-forEach-and-update` [O]).
    private var rawChildren: [[UInt32]] = []
    /// The child tag of each entry of `rawChildren`, in the same position: two bits (`AGSubgraphAddChild2`), zero when linked
    /// without a tag.
    /// Child tags per parent, allocated only once a parent gets a non-zero tag (most links are untagged, so the common
    /// case keeps no tag array). `nil` means every child of that parent has tag 0.
    private var rawTags: [[UInt8]?] = []
    /// For each slot `c`, `positionInParents[c][k]` is the index of `c` inside `rawChildren[parents[c][k]]`, enabling
    /// O(1) tombstoning when `c` is unlinked or released.
    private var positionInParents: [[UInt32]] = []
    /// Number of ``none`` tombstones currently in `rawChildren[p]`; compacted when tombstones reach half of
    /// `rawChildren[p].count`.
    private var childTombstoneCount: [UInt32] = []
    private(set) var contexts: [UInt32] = []
    /// Set on a subgraph that is being invalidated or waits for the end of the update that asked for it: nothing can be
    /// created in it, but what it owns can still be read until it is freed.
    private var falling: [Bool] = []
    var dirtyOwnFlags: [UInt8] = []
    var dirtyDescendantFlags: [UInt8] = []
    /// The attribute flags a subgraph and its descendants have ever carried (what `Subgraph.intersects(flags:)` and the cut of `forEach` read).
    /// It only grows: native does not shrink it when a flag is cleared, when a child is unlinked or when a child dies (oracle scenarios
    /// `ver8c`, `ver9a`, `ver9b`, `ver9d`, `ver9e`, `ver9f`); a child's flags enter its parents when it is linked and when it is marked.
    private(set) var flagSummary: [UInt8] = []
    /// Where the next allocation of the subgraph goes in its native page: the offset inside the current page and how many pages it has used. Native
    /// allocates the nodes of a subgraph from pages of 512 bytes whose first 24 are a header; `forEach` visits the newest page first.
    private var zoneOffset: [Int32] = []
    private var zonePages: [Int32] = []
    /// The pages of the graph and what each subgraph holds of them (see ``PageTable``).
    private let pageTable = PageTable()
    private var visitedEpoch: [UInt32] = []
    private var currentEpoch: UInt32 = 0
    private var freeList: [UInt32] = []
    private(set) var liveCount = 0
    /// Number of subgraphs ever allocated, the root included.
    private(set) var createdCount = 0

    /// Number of slots ever created (live or free).
    var slotCount: Int { generations.count }

    /// Number of free slots waiting to be reused.
    var freeListCount: Int { freeList.count }

    mutating func allocate(parent: SubgraphID?, context: UInt32? = nil) -> SubgraphID {
        liveCount += 1
        createdCount += 1
        let index: UInt32
        if let reused = freeList.popLast() {
            index = reused
        } else {
            generations.append(generationBase | 1)
            members.append([])
            parents.append([])
            rawChildren.append([])
            rawTags.append(nil)
            positionInParents.append([])
            childTombstoneCount.append(0)
            contexts.append(SubgraphTable.defaultContext)
            falling.append(false)
            dirtyOwnFlags.append(0)
            dirtyDescendantFlags.append(0)
            flagSummary.append(0)
            zoneOffset.append(0)
            zonePages.append(0)
            pageTable.addSlot()
            visitedEpoch.append(0)
            index = UInt32(generations.count - 1)
        }
        let i = Int(index)
        let resolvedContext = context ?? parent.map { contexts[Int($0.index)] } ?? SubgraphTable.defaultContext
        contexts[i] = resolvedContext
        if let parent {
            let p = Int(parent.index)
            let pos = UInt32(rawChildren[p].count)
            rawChildren[p].append(index)
            if rawTags[p] != nil { rawTags[p]!.append(0) }
            parents[i].append(parent.index)
            positionInParents[i].append(pos)
        }
        return SubgraphID(index: index, generation: generations[i])
    }

    func isLive(_ id: SubgraphID) -> Bool {
        let index = Int(id.index)
        return index < generations.count && generations[index] == id.generation
    }

    func isFalling(index: UInt32) -> Bool { falling[Int(index)] }
    mutating func setFalling(index: UInt32, _ value: Bool) { falling[Int(index)] = value }
    func context(of index: UInt32) -> UInt32 { contexts[Int(index)] }

    /// The ID of the live subgraph in a slot.
    func id(at index: UInt32) -> SubgraphID { SubgraphID(index: index, generation: generations[Int(index)]) }

    /// The first parent of a subgraph, if any.
    func parent(of id: SubgraphID) -> SubgraphID? {
        guard let first = parents[Int(id.index)].first else { return nil }
        return self.id(at: first)
    }

    /// All living parent indices of a subgraph.
    func parents(of index: UInt32) -> [UInt32] {
        parents[Int(index)]
    }

    /// The children of a subgraph, in the order they were linked.
    func children(of index: UInt32) -> [UInt32] {
        let p = Int(index)
        if childTombstoneCount[p] == 0 {
            return rawChildren[p]
        }
        return rawChildren[p].filter { $0 != SubgraphTable.none }
    }

    /// The live children of a subgraph with their tags, in the order they were linked.
    func childrenWithTags(of index: UInt32) -> [(child: UInt32, tag: UInt8)] {
        let p = Int(index)
        var result: [(child: UInt32, tag: UInt8)] = []
        for (position, child) in rawChildren[p].enumerated() where child != SubgraphTable.none {
            result.append((child, rawTags[p]?[position] ?? 0))
        }
        return result
    }

    /// Compacts `rawChildren[p]` in place when its tombstone count reaches at least half of its buffer length (minimum
    /// 64), updating `positionInParents` of each surviving child in O(surviving) so amortized removal is O(1) while
    /// preserving exact creation/link order.
    private mutating func compactChildrenIfNeeded(of parent: UInt32) {
        let p = Int(parent)
        let dead = Int(childTombstoneCount[p])
        let total = rawChildren[p].count
        guard dead >= 64 && dead * 2 >= total else { return }
        var write = 0
        var keptTags: [UInt8]? = rawTags[p] == nil ? nil : []
        for read in 0..<total {
            let child = rawChildren[p][read]
            guard child != SubgraphTable.none else { continue }
            keptTags?.append(rawTags[p]?[read] ?? 0)
            if write != read {
                rawChildren[p][write] = child
                let c = Int(child)
                if let k = parents[c].firstIndex(of: parent) {
                    positionInParents[c][k] = UInt32(write)
                }
            }
            write += 1
        }
        rawChildren[p].removeSubrange(write..<total)
        rawTags[p] = keptTags
        childTombstoneCount[p] = 0
    }

    /// Marks `child` as a tombstone at `pos` inside `rawChildren[parent]`.
    private mutating func markChildTombstone(in parent: UInt32, at pos: UInt32) {
        let p = Int(parent)
        let idx = Int(pos)
        if idx < rawChildren[p].count && rawChildren[p][idx] != SubgraphTable.none {
            rawChildren[p][idx] = SubgraphTable.none
            childTombstoneCount[p] &+= 1
            compactChildrenIfNeeded(of: parent)
        }
    }

    /// Links `child` under `parent` in the DAG. Rejects self-links and cycles.
    ///
    /// The cycle check walks the ancestors of `parent` (O(depth)), so it only runs when `child` already has children:
    /// a childless `child` cannot be an ancestor of `parent`, so linking it cannot close a cycle. That keeps building a
    /// chain top-down (the usual host pattern) O(1) per call instead of O(depth) [measured here; see
    /// `SubgraphChainPerformanceTests`]. Native `Subgraph::add_child` checks only the graph and a duplicate parent and
    /// does no ancestor walk apart from flag propagation [O, PHASE12 disassembly]; native timing for 20,000 links was
    /// 52 ms [O]. The cycle rejection itself is this engine's own addition (native behaviour on a cycle is [?]).
    mutating func addChild(_ child: UInt32, to parent: UInt32, tag: UInt8 = 0) {
        precondition(child != parent, "addChild: a subgraph cannot be its own parent")
        let p = Int(parent)
        let c = Int(child)
        let childHasLiveChildren = rawChildren[c].count > Int(childTombstoneCount[c])
        precondition(!childHasLiveChildren || !isAncestor(child, of: parent),
                     "addChild: cycle detected in subgraph DAG")
        precondition(!parents[c].contains(parent), "child already attached to new parent")
        let pos = UInt32(rawChildren[p].count)
        rawChildren[p].append(child)
        if rawTags[p] == nil && tag & 0x3 != 0 {
            rawTags[p] = [UInt8](repeating: 0, count: rawChildren[p].count - 1)
        }
        if rawTags[p] != nil { rawTags[p]!.append(tag & 0x3) }
        parents[c].append(parent)
        positionInParents[c].append(pos)
        addFlagSummary(flagSummary[c], on: parent)
        let dirty = dirtyOwnFlags[c] | dirtyDescendantFlags[c]
        if dirtyDescendantFlags[p] & dirty != dirty {
            dirtyDescendantFlags[p] |= dirty
            propagateDirtyFlags(dirtyOwnFlags[p] | dirtyDescendantFlags[p], from: parent)
        }
    }

    /// Reserves `size` bytes with the given alignment in the pages of subgraph `index` and returns the number of the page they landed in.
    mutating func allocateInZone(of index: UInt32, size: Int, alignment: Int) -> UInt32 {
        allocateInZoneNative(of: index, size: size, alignment: alignment).page
    }

    /// The same, and also the offset of the reservation in the page table of the graph: the number of its page times 512 plus its position in the
    /// page, which is what native AttributeGraph calls the identifier of an attribute.
    mutating func allocateInZoneNative(of index: UInt32, size: Int, alignment: Int) -> (page: UInt32, offset: UInt32) {
        let i = Int(index)
        let align = Int32(max(alignment, 4))
        let bytes = Int32(size)
        if bytes <= 16, let block = pageTable.takeRemnant(of: i, bytes: bytes, align: align) {
            let table = pageTable.tablePage(of: i, local: block.page, currentLocal: zonePages[i] - 1)
            return (UInt32(block.page), table &* 512 &+ UInt32(block.start))
        }
        var start = (zoneOffset[i] + align - 1) & ~(align - 1)
        if zonePages[i] == 0 || start + bytes > 512 {
            if zonePages[i] > 0 { pageTable.leave(subgraph: i, local: zonePages[i] - 1, offset: zoneOffset[i]) }
            zonePages[i] += 1
            pageTable.take(for: i)
            start = (24 + align - 1) & ~(align - 1)
        }
        zoneOffset[i] = start + bytes
        return (UInt32(zonePages[i] - 1), pageTable.currentPage(of: i) &* 512 &+ UInt32(start))
    }

    /// Makes room for an edge vector of `newSize` bytes in the pages of subgraph `index`, as native `zone::realloc_bytes` (15.8.3
    /// `0x1b1a49f1c`) does for `vector<InputEdge>` and `vector<OutputEdge>`: the vector grows in place when it ends where its page is in use
    /// and the page has room; otherwise it takes a free block of its new size or the end of the page (`alloc_bytes_recycle`), and its old
    /// block goes to the free list. Only the room is modeled: the edges themselves stay in the node table.
    mutating func reallocEdgeBlock(of index: UInt32, block: inout EdgeBlock, newSize: Int32, align: Int32) {
        let i = Int(index)
        if block.size > 0, zonePages[i] > 0, block.page == zonePages[i] - 1, block.start + block.size == zoneOffset[i],
           block.start + newSize <= 512 {
            zoneOffset[i] = block.start + newSize
            block.size = newSize
            return
        }
        let page: Int32, start: Int32
        if let taken = pageTable.takeRemnant(of: i, bytes: newSize, align: align) {
            (page, start) = taken
        } else {
            var at = (zoneOffset[i] + align - 1) & ~(align - 1)
            if zonePages[i] == 0 || at + newSize > 512 {
                if zonePages[i] > 0 { pageTable.leave(subgraph: i, local: zonePages[i] - 1, offset: zoneOffset[i]) }
                zonePages[i] += 1
                pageTable.take(for: i)
                at = (24 + align - 1) & ~(align - 1)
            }
            zoneOffset[i] = at + newSize
            (page, start) = (zonePages[i] - 1, at)
        }
        if block.size > 0 { pageTable.giveBlock(of: i, local: block.page, start: block.start, size: block.size) }
        block = EdgeBlock(page: page, start: start, size: newSize)
    }

    /// Adds `flags` to the summary of `sgIndex` and of every ancestor.
    mutating func addFlagSummary(_ flags: UInt8, on sgIndex: UInt32) {
        guard flags != 0 else { return }
        var queue = [sgIndex]
        var head = 0
        while head < queue.count {
            let i = Int(queue[head]); head += 1
            if (flagSummary[i] & flags) == flags { continue }
            flagSummary[i] |= flags
            queue.append(contentsOf: parents[i])
        }
    }

    /// Unlinks `child` from `parent` without invalidating `child`. Native `AG::Subgraph::remove_child` moves the last child
    /// into the removed slot (swap-remove), so the sibling order is not preserved: the last live child takes `child`'s
    /// place (oracle scenario `subgraph-sibling-order-after-remove`).
    mutating func removeChild(_ child: UInt32, from parent: UInt32) {
        let c = Int(child)
        guard let k = parents[c].firstIndex(of: parent) else { return }
        let pos = Int(positionInParents[c][k])
        parents[c].remove(at: k)
        positionInParents[c].remove(at: k)
        let p = Int(parent)
        // Drop trailing tombstones so the last entry is a live child.
        var last = rawChildren[p].count - 1
        while last >= 0 && rawChildren[p][last] == SubgraphTable.none {
            childTombstoneCount[p] &-= 1
            rawChildren[p].removeLast()
            rawTags[p]?.removeLast()
            last -= 1
        }
        if last > pos {
            let moved = rawChildren[p][last]
            rawChildren[p][pos] = moved
            if rawTags[p] != nil { rawTags[p]![pos] = rawTags[p]![last] }
            let m = Int(moved)
            if let mk = parents[m].firstIndex(of: parent) {
                positionInParents[m][mk] = UInt32(pos)
            }
        }
        rawChildren[p].removeLast()
        rawTags[p]?.removeLast()
    }

    private mutating func nextEpoch() -> UInt32 {
        currentEpoch &+= 1
        if currentEpoch == 0 {
            visitedEpoch.replaceSubrange(0..<visitedEpoch.count, with: repeatElement(0, count: visitedEpoch.count))
            currentEpoch = 1
        }
        return currentEpoch
    }

    /// Whether `ancestor` is `node` or an ancestor of `node` in the subgraph DAG. Iterative with epoch deduplication.
    mutating func isAncestor(_ ancestor: UInt32, of node: UInt32) -> Bool {
        if ancestor == node { return true }
        let epoch = nextEpoch()
        var stack: [UInt32] = [node]
        visitedEpoch[Int(node)] = epoch
        while let current = stack.popLast() {
            for p in parents[Int(current)] {
                if p == ancestor { return true }
                if visitedEpoch[Int(p)] != epoch {
                    visitedEpoch[Int(p)] = epoch
                    stack.append(p)
                }
            }
        }
        return false
    }

    /// The subgraph and all its non-falling descendants in pre-order where child subgraphs are visited in reverse
    /// creation order, matching `Subgraph.forEach` and `Subgraph.update(flags:)` in native AttributeGraph.
    /// Deduplicates DAG diamonds with `visitedEpoch` and uses an explicit stack.
    ///
    /// With `context`, a subgraph of another context is skipped together with everything below it, as native `Subgraph::apply` does
    /// (it pushes the children only of the subgraphs it processes).
    mutating func reverseCreationSubgraphOrder(from root: UInt32, context: UInt32? = nil) -> [UInt32] {
        guard !falling[Int(root)] else { return [] }
        let epoch = nextEpoch()
        var result: [UInt32] = []
        var stack: [UInt32] = [root]
        while let current = stack.popLast() {
            let c = Int(current)
            if falling[c] || visitedEpoch[c] == epoch { continue }
            if let context, contexts[c] != context { continue }
            visitedEpoch[c] = epoch
            result.append(current)
            for child in rawChildren[c] where child != SubgraphTable.none {
                let ci = Int(child)
                if !falling[ci] && visitedEpoch[ci] != epoch {
                    stack.append(child)
                }
            }
        }
        return result
    }

    /// Removes a cached node before its slot can be reused by another attribute.
    mutating func remove(member: UInt32, from index: UInt32) {
        members[Int(index)].removeAll { $0 == member }
    }

    mutating func add(member: UInt32, to id: SubgraphID) { members[Int(id.index)].append(member) }

    /// Computes the context-aware invalidation closure from `root`:
    /// - Children sharing `contexts[root]` are invalidated (deduplicated) and returned in parent-before-child LIFO order.
    /// - Children in a different context are NOT invalidated; their `(parent, child)` edges are returned in `detachedEdges`.
    ///
    /// Like native `invalidate_now`, it swap-removes each same-context child from the child lists of the child's other
    /// parents at the moment it processes the dying parent, so a parent that is itself part of the cascade and is
    /// processed later walks its already-modified list (oracle fuzzer seed 230).
    mutating func invalidationPlan(from root: UInt32) -> (toInvalidate: [UInt32], detachedEdges: [(parent: UInt32, child: UInt32)]) {
        let rootContext = contexts[Int(root)]
        let epoch = nextEpoch()
        var toInvalidate: [UInt32] = []
        var detachedEdges: [(parent: UInt32, child: UInt32)] = []
        var stack: [UInt32] = [root]
        visitedEpoch[Int(root)] = epoch

        while let current = stack.popLast() {
            toInvalidate.append(current)
            for child in rawChildren[Int(current)] where child != SubgraphTable.none {
                let ci = Int(child)
                if contexts[ci] == rootContext {
                    for other in parents[ci] where other != current {
                        removeChild(child, from: other)
                    }
                    if visitedEpoch[ci] != epoch {
                        visitedEpoch[ci] = epoch
                        stack.append(child)
                    }
                } else {
                    detachedEdges.append((current, child))
                }
            }
        }
        return (toInvalidate, detachedEdges)
    }

    /// Takes the attribute slots a subgraph owned (the subgraph itself is released with ``release(_:)``).
    mutating func takeMembers(of index: UInt32) -> [UInt32] {
        let owned = members[Int(index)]
        members[Int(index)] = []
        return owned
    }

    /// Releases a subgraph whose attributes were already freed: unlinks it from all living parents and children,
    /// bumps the generation and queues the slot for reuse.
    mutating func release(index: UInt32) {
        let i = Int(index)
        // Native `invalidate_now` removes a dying child from the child list of every other parent with swap-remove, so a
        // parent that stays alive keeps the swap-remove order (oracle scenario
        // `sibling-shared-child-cascade-from-parent-death`).
        while let p = parents[i].first {
            removeChild(index, from: p)
        }
        for c in rawChildren[i] where c != SubgraphTable.none {
            let ci = Int(c)
            if let k = parents[ci].firstIndex(of: index) {
                parents[ci].remove(at: k)
                positionInParents[ci].remove(at: k)
            }
        }
        parents[i] = []
        positionInParents[i] = []
        rawChildren[i] = []
        rawTags[i] = nil
        childTombstoneCount[i] = 0
        falling[i] = false
        members[i] = []
        contexts[i] = SubgraphTable.defaultContext
        // Same rule as `NodeTable.free(index:)`: a slot whose 16 reuse bits are used up is retired.
        let generation = generations[i]
        dirtyOwnFlags[i] = 0
        dirtyDescendantFlags[i] = 0
        flagSummary[i] = 0
        zoneOffset[i] = 0
        zonePages[i] = 0
        pageTable.release(subgraph: i)
        if generation & 0xFFFF != 0xFFFF {
            generations[i] = generation + 1
            freeList.append(index)
        } else {
            generations[i] = generation & 0xFFFF_0000       // counter 0 is never handed out: no ID matches the slot again
        }
        liveCount -= 1
    }

    mutating func markDirtyFlags(_ flags: UInt8, on sgIndex: UInt32) {
        guard flags != 0 else { return }
        let start = Int(sgIndex)
        guard start < dirtyOwnFlags.count else { return }
        if (dirtyOwnFlags[start] & flags) == flags { return }
        dirtyOwnFlags[start] |= flags

        propagateDirtyFlags(flags, from: sgIndex)
    }

    private mutating func propagateDirtyFlags(_ flags: UInt8, from sgIndex: UInt32) {
        var queue = parents[Int(sgIndex)]
        var head = 0
        while head < queue.count {
            let p = Int(queue[head])
            head += 1
            if (dirtyDescendantFlags[p] & flags) == flags { continue }
            dirtyDescendantFlags[p] |= flags
            queue.append(contentsOf: parents[p])
        }
    }

    mutating func clearDirtyFlags(_ flags: UInt8, on sgIndex: UInt32) {
        let i = Int(sgIndex)
        guard i < dirtyOwnFlags.count else { return }
        dirtyOwnFlags[i] &= ~flags
        dirtyDescendantFlags[i] &= ~flags
    }
}
