/// Shared mutable storage backing one or more ``Graph`` handles (`AG::Graph` in native AttributeGraph).
///
/// Each user-facing ``Graph`` handle owns its own ``GraphContext``, root subgraph, current creation scope, and
/// invalidation flag, and holds a strong reference to a `GraphStorage`. Handles never strongly retain one another,
/// so releasing any handle by ARC destroys only its own context and subgraphs while sibling handles keep the shared
/// storage alive.
@usableFromInline
final class GraphStorage {
    struct WeakGraphContext {
        weak var value: GraphContext?
    }

    struct WeakGraphHandle {
        weak var value: Graph?
    }

    @exclusivity(unchecked) var table = NodeTable()
    @usableFromInline let graphTag: UInt32
    @exclusivity(unchecked) var comparators = ValueComparator.Cache()
    @exclusivity(unchecked) var subgraphs = SubgraphTable()
    @exclusivity(unchecked) public internal(set) var globalVersion: UInt32 = 1

    // Subgraph invalidation and node caches.
    @exclusivity(unchecked) var subgraphObservers: [UInt32: [Observer]] = [:]
    @exclusivity(unchecked) var deferredInvalidations: [Subgraph] = []
    @exclusivity(unchecked) var nodeCaches: [UInt32: SubgraphNodeCache] = [:]
    /// The cached node that the next node made takes the place of (`Graph.noNode`: none); see `Graph.cachedAttribute`.
    @exclusivity(unchecked) var recyclingNode: UInt32 = Graph.noNode
    /// The native layouts of the bodies and values the graph has placed (`nativeBodyLayout(of:)`), so a new node does not take a lock.
    @exclusivity(unchecked) var nativeLayouts = NativeLayoutCache()
    @exclusivity(unchecked) var updateContexts: [WeakGraphContext] = []
    @exclusivity(unchecked) var nextGraphContextID: UInt32 = 1
    var nextSubgraphContextID: UInt32 = 2
    @exclusivity(unchecked) var hasAnyInvalidationCallback = false
    @exclusivity(unchecked) var hasAnyPendingUpdateCallback = false
    @exclusivity(unchecked) @usableFromInline var readEpoch: UInt32 = 0
    weak var defaultContextRef: GraphContext?
    @exclusivity(unchecked) var isInUpdateCallback = false
    @exclusivity(unchecked) var edgeComparators: [UInt32: [UInt32: (Any, Any) -> Bool]] = [:]
    @exclusivity(unchecked) var stickyChangedEdges: [UInt32: Set<UInt32>] = [:]
    @exclusivity(unchecked) var offsetIndirects: [UInt32: (offset: Int, size: Int)] = [:]
    /// The `(accumulated offset, size)` range of the indirect nodes that stated a size (`createIndirect(size:)`), which are not offset attributes.
    @exclusivity(unchecked) var indirectRanges: [UInt32: (offset: Int, size: Int)] = [:]
    @exclusivity(unchecked) var offsetFieldReaders: [UInt32: () -> Any] = [:]
    /// The comparison of the member an offset projects, for an offset whose source has a policy of the engine's own (no native mode).
    @exclusivity(unchecked) var offsetMemberComparators: [UInt32: (Any, Any) -> Bool] = [:]
    @exclusivity(unchecked) var indirectsWithOffsetInChain: Set<UInt32> = []
    @exclusivity(unchecked) var isInvalidating = false
    @exclusivity(unchecked) var deferringSubgraphInvalidationDepth = 0

    // Update machinery.
    @exclusivity(unchecked) var frames: [UpdateFrame] = []
    /// The nodes whose rule body is running, innermost last: the readers that see a stored value change as it happens
    /// (``Graph/markChangedEdges(of:)``).
    @exclusivity(unchecked) var runningBodies: [UInt32] = []
    /// `runningBodies.count`, kept apart so the check that every stored value makes is one integer load.
    @exclusivity(unchecked) var runningBodyCount = 0
    /// The nodes the walk of ``Graph/markChangedEdges(of:)`` reached, reused from one write to the next: a new array and set per
    /// write cost ~300 ns in a write through an offset indirect [O].
    @exclusivity(unchecked) var markWalk: [UInt32] = []
    var nestedUpdateDepth = 0
    var maxNestedUpdateDepth = 0
    var stackMarginBytes = Graph.defaultStackMarginBytes
    @exclusivity(unchecked) @usableFromInline var evaluatingNode: UInt32 = Graph.noNode
    var activeRuleContext: Any?
    var flagMarkSequence: [UInt32: UInt64] = [:]
    var flagMarkCounter: UInt64 = 0
    @exclusivity(unchecked) var isResumingStep = false
    @exclusivity(unchecked) var recalculationCount = 0

    // Counters behind `counter(for:)`.
    @exclusivity(unchecked) var transactionCount: UInt64 = 0
    @exclusivity(unchecked) var updateCount: UInt64 = 0
    @exclusivity(unchecked) var mainThreadHandler: ((() -> Void) -> Void)?
    @exclusivity(unchecked) var mainHandlerPasses: UInt64 = 0
    @exclusivity(unchecked) var outputWrites: Set<UInt32> = []
    @exclusivity(unchecked) var outputScratch: [AnyObject] = []
    @exclusivity(unchecked) var changeCount: UInt64 = 0
    @exclusivity(unchecked) var createdNodeCount: UInt64 = 0
    @exclusivity(unchecked) var countsUpdateOnNextRule = false
    let graphCounterID: UInt64
    @exclusivity(unchecked) var needsUpdateFlag = false

    // Propagation and notifications.
    @exclusivity(unchecked) var dirtyStack: [UInt32] = []
    @exclusivity(unchecked) var pendingNotifications: [UInt32] = []
    @exclusivity(unchecked) var observers: [UInt32: [Observer]] = [:]
    @exclusivity(unchecked) var nextObserverID = 0
    @exclusivity(unchecked) var batchDepth = 0
    @exclusivity(unchecked) var isFlushing = false

    #if DEBUG && !SAG_UNCHECKED
    let owningThread = currentThreadToken()
    #endif

    /// The primary root subgraph of this storage (never invalidated).
    let rootSubgraph: Subgraph
    /// Live synthetic per-handle root subgraph indices (not visible to Apple parent/counter APIs).
    @exclusivity(unchecked) var syntheticRootSubgraphs: Set<UInt32>
    /// Total synthetic per-handle root subgraphs ever allocated in this storage.
    @exclusivity(unchecked) var createdSyntheticRootSubgraphs: Int = 1
    /// Active subgraph scope set by `withCurrent(_:_:)` or `Subgraph.current = ...`, shared across all handles of
    /// this storage (including `registryGraph`). When `nil`, each handle falls back to its own `rootSubgraph`.
    @exclusivity(unchecked) var activeSubgraph: SubgraphID?

    /// The deadline in effect (set by ``Graph/withDeadline(_:_:)``), or `nil` when none is.
    var deadline: ContinuousClock.Instant?

    /// Weak reference to the primary public ``Graph`` handle (never strongly retained by storage).
    weak var primaryHandle: Graph?
    /// Weak mapping from `SubgraphContext.rawValue` to the public ``Graph`` handle owning that context.
    @exclusivity(unchecked) var contextHandles: [UInt32: WeakGraphHandle] = [:]

    /// Resolves the live public ``Graph`` handle that owns `ctxRaw`, without strongly retaining any handle.
    @inline(__always)
    func publicHandle(forSubgraphContext ctxRaw: UInt32) -> Graph? {
        if ctxRaw == SubgraphTable.defaultContext {
            return primaryHandle
        }
        if let handle = contextHandles[ctxRaw]?.value {
            return handle
        }
        return primaryHandle
    }

    /// Returns any live public handle backed by this storage, or a short-lived internal view when all public handles
    /// have already begun deallocating (e.g. during `GraphContext.deinit`).
    @inline(__always)
    func anyLiveHandle() -> Graph {
        if let primary = primaryHandle {
            return primary
        }
        for entry in contextHandles.values {
            if let handle = entry.value {
                return handle
            }
        }
        return Graph(internalViewOf: self)
    }

    init() {
        let tag = GraphRegistry.reserveTag()
        graphTag = tag
        graphCounterID = GraphRegistry.reserveCounterIDs()
        table.generationBase = tag << 16
        subgraphs.generationBase = tag << 16
        let root = subgraphs.allocate(parent: nil)
        rootSubgraph = Subgraph(id: root)
        syntheticRootSubgraphs = [root.index]
        ThreadLocalSubgraph.resetCleared()
        GraphRegistry.bind(tag: tag, to: self)
    }

    deinit {
        table.destroyRemainingBodies()
        GraphRegistry.release(tag: graphTag)
    }
}
