/// The room native gives the input or output edge vector of a node in the pages of a subgraph: the index of the page among the subgraph's
/// own, the position in it and the size in bytes (0 before the first edge). See `SubgraphTable.reallocEdgeBlock`.
struct EdgeBlock {
    var page: Int32 = 0
    var start: Int32 = 0
    var size: Int32 = 0
}

/// The input and output edge vectors of one node, kept together so that making a node appends one element.
struct EdgeBlocks {
    var input = EdgeBlock()
    var output = EdgeBlock()
}

/// Slot table of the nodes of a graph, as parallel arrays indexed by slot.
///
/// The common part of a node (state bits, version, edges, owner) is not generic and holds no reference counting, which
/// is what made propagation 3.8× faster in the storage study (G1–G3). Only `boxes` holds a reference.
struct NodeTable {
    private(set) var generations: [UInt32] = []
    /// The graph tag in the top 16 bits of every generation of this table (see `GraphRegistry`).
    var generationBase: UInt32 = 0
    var state: [UInt16] = []
    var flags: [UInt8] = []
    var versions: [UInt32] = []
    var inputs: [[InputEdge]] = []
    var outputs: [[UInt32]] = []
    /// The page of its subgraph each node sits in (see `SubgraphTable.allocateInZone`).
    var pages: [UInt32] = []
    /// The identifier native would give the node: where it sits in the page table of the graph (see `SubgraphTable.allocateInZoneNative`).
    var nativeOffsets: [UInt32] = []
    /// Where native would keep the input vector of the node (in the node's subgraph) and its output vector (in the same subgraph).
    var edgeBlocks: [EdgeBlocks] = []
    private(set) var owners: [UInt32] = []
    private(set) var boxes: [NodeBox?] = []
    /// The slots of freed nodes, by the native offset the node had. Native names an attribute by its offset in the page table, so a handle to a
    /// freed attribute equals the next attribute that lands at that offset and no other: a new node takes the slot that was parked at its offset, and
    /// otherwise a new slot. A slot is not given to a node at another offset.
    /// Indexed by the native offset divided by 4 and holding the slot plus one (0 when none), so that looking for a slot costs no hashing.
    private var parked: [UInt32] = []
    private var parkedCount = 0
    private(set) var liveCount = 0
    /// Live and ever-created nodes that carry `NodeState.indirect`, which native `AGGraphGetCounter` leaves out of
    /// `nodes` and `createdNodes`.
    private(set) var liveIndirectCount = 0
    private(set) var createdIndirectCount = 0

    /// Number of slots ever created (live or free).
    var slotCount: Int { generations.count }

    /// Number of free slots waiting to be reused.
    var freeListCount: Int { parkedCount }

    /// Reserves a slot (the one parked at `nativeOffset` if any) and stores the node in it.
    mutating func allocate(owner: UInt32, box: NodeBox, state initialState: UInt16, version: UInt32, nativeOffset: UInt32) -> AttributeID {
        liveCount += 1
        if initialState & NodeState.indirect != 0 {
            liveIndirectCount += 1
            createdIndirectCount += 1
        }
        if parkedCount > 0, Int(nativeOffset >> 2) < parked.count, parked[Int(nativeOffset >> 2)] != 0 {
            let index = parked[Int(nativeOffset >> 2)] - 1
            parked[Int(nativeOffset >> 2)] = 0
            parkedCount -= 1
            let i = Int(index)
            state[i] = initialState
            flags[i] = 0
            versions[i] = version
            owners[i] = owner
            boxes[i] = box
            pages[i] = 0
            nativeOffsets[i] = nativeOffset
            edgeBlocks[i] = EdgeBlocks()
            return AttributeID(index: index, generation: generations[i])
        }
        generations.append(generationBase | 1)
        state.append(initialState)
        flags.append(0)
        versions.append(version)
        inputs.append([])
        outputs.append([])
        owners.append(owner)
        boxes.append(box)
        pages.append(0)
        nativeOffsets.append(nativeOffset)
        edgeBlocks.append(EdgeBlocks())
        return AttributeID(index: UInt32(generations.count - 1), generation: generations[generations.count - 1])
    }

    /// Whether the ID names a live node.
    func isLive(_ id: AttributeID) -> Bool {
        let index = Int(id.index)
        return index < generations.count && generations[index] == id.generation && boxes[index] != nil
    }

    func isLive(index: UInt32) -> Bool { boxes[Int(index)] != nil }

    func box(at index: UInt32) -> NodeBox { boxes[Int(index)].unsafelyUnwrapped }

    func owner(at index: UInt32) -> UInt32 { owners[Int(index)] }

    /// Frees a slot: drops the node, bumps the generation (so old IDs stop resolving) and queues the slot for reuse.
    /// Puts `box` in the live node `index` in place of its body, which is destroyed; the node keeps its slot, generation, state,
    /// flags, edges and the value `box` adopts (see `Graph.cachedAttribute`).
    mutating func replaceBox(at index: UInt32, with box: NodeBox) {
        let i = Int(index)
        boxes[i]?.destroyBody()
        boxes[i] = box
    }

    mutating func free(index: UInt32) {
        let i = Int(index)
        if state[i] & NodeState.indirect != 0 { liveIndirectCount -= 1 }
        boxes[i]?.destroyBody()
        boxes[i] = nil
        state[i] = 0
        flags[i] = 0
        inputs[i] = []
        outputs[i] = []
        // The low 16 bits count the reuses of the slot. When they are used up the slot is retired instead of wrapping, so
        // the tag in the top bits is never disturbed and an old ID never matches a later node.
        let generation = generations[i]
        if generation & 0xFFFF != 0xFFFF {
            generations[i] = generation + 1
            let key = Int(nativeOffsets[i] >> 2)
            if key >= parked.count { parked += [UInt32](repeating: 0, count: max(key + 1 - parked.count, parked.count)) }
            if parked[key] == 0 { parkedCount += 1 }
            parked[key] = index + 1
        } else {
            generations[i] = generation & 0xFFFF_0000       // counter 0 is never handed out: no ID matches the slot again
        }
        liveCount -= 1
    }

    /// Destroys the bodies of nodes that remain live when their graph storage is released.
    mutating func destroyRemainingBodies() {
        for box in boxes {
            box?.destroyBody()
        }
    }
}
