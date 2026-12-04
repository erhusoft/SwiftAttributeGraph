/// An attribute graph: attributes with a value or a rule, the dependencies between them, and the subgraphs that own
/// them.
///
/// A graph belongs to **one thread**: it is not `Sendable` and every operation assumes it is not used concurrently
/// (debug builds check it). Programming errors (a dead ID, a cycle, a wrong type, writing from inside a rule) stop the
/// program with `precondition`; nothing here throws.
public final class Graph {
    /// Marks "no rule is running".
    static let noNode = UInt32.max

    /// Shared mutable storage backing this handle (`AG::Graph`). Strongly owned by every handle; `GraphStorage` holds
    /// only weak back-references to handles so releasing any handle by ARC destroys only its own context and subgraphs.
    @usableFromInline let storage: GraphStorage
    /// Active graph context owned by this handle (`nil` only for short-lived internal teardown views).
    let activeContext: GraphContext?
    /// Whether this handle has been invalidated (`AGGraphInvalidate`).
    @exclusivity(unchecked) public internal(set) var isInvalidated: Bool = false
    /// The subgraph every attribute is born in until ``withCurrent(_:_:)`` says otherwise. It cannot be invalidated.
    public let rootSubgraph: Subgraph
    /// Effective current creation subgraph: the active scope if one is installed, otherwise this handle's root.
    var currentSubgraph: SubgraphID { @inline(__always) get { storage.activeSubgraph ?? rootSubgraph.id } }

    typealias WeakGraphContext = GraphStorage.WeakGraphContext

    // Shared storage accessors (zero-copy forwarding to `storage`).
    var table: NodeTable {
        @inline(__always) _read { yield storage.table }
        @inline(__always) _modify { yield &storage.table }
    }
    @usableFromInline var graphTag: UInt32 { @inline(__always) get { storage.graphTag } }
    var comparators: ValueComparator.Cache {
        @inline(__always) _read { yield storage.comparators }
        @inline(__always) _modify { yield &storage.comparators }
    }
    var subgraphs: SubgraphTable {
        @inline(__always) _read { yield storage.subgraphs }
        @inline(__always) _modify { yield &storage.subgraphs }
    }
    /// Global epoch counter bumped every time an attribute value in the graph changes.
    public internal(set) var globalVersion: UInt32 {
        @inline(__always) get { storage.globalVersion }
        @inline(__always) set { storage.globalVersion = newValue }
    }
    var subgraphObservers: [UInt32: [Observer]] {
        @inline(__always) _read { yield storage.subgraphObservers }
        @inline(__always) _modify { yield &storage.subgraphObservers }
    }
    var deferredInvalidations: [Subgraph] {
        @inline(__always) _read { yield storage.deferredInvalidations }
        @inline(__always) _modify { yield &storage.deferredInvalidations }
    }
    var nodeCaches: [UInt32: SubgraphNodeCache] {
        @inline(__always) _read { yield storage.nodeCaches }
        @inline(__always) _modify { yield &storage.nodeCaches }
    }
    var updateContexts: [WeakGraphContext] {
        @inline(__always) _read { yield storage.updateContexts }
        @inline(__always) _modify { yield &storage.updateContexts }
    }
    var nextGraphContextID: UInt32 {
        @inline(__always) get { storage.nextGraphContextID }
        @inline(__always) set { storage.nextGraphContextID = newValue }
    }
    var hasAnyInvalidationCallback: Bool {
        @inline(__always) get { storage.hasAnyInvalidationCallback }
        @inline(__always) set { storage.hasAnyInvalidationCallback = newValue }
    }
    var hasAnyPendingUpdateCallback: Bool {
        @inline(__always) get { storage.hasAnyPendingUpdateCallback }
        @inline(__always) set { storage.hasAnyPendingUpdateCallback = newValue }
    }
    @usableFromInline var readEpoch: UInt32 {
        @inline(__always) get { storage.readEpoch }
        @inline(__always) set { storage.readEpoch = newValue }
    }
    var isInUpdateCallback: Bool {
        @inline(__always) get { storage.isInUpdateCallback }
        @inline(__always) set { storage.isInUpdateCallback = newValue }
    }
    var edgeComparators: [UInt32: [UInt32: (Any, Any) -> Bool]] {
        @inline(__always) _read { yield storage.edgeComparators }
        @inline(__always) _modify { yield &storage.edgeComparators }
    }
    var stickyChangedEdges: [UInt32: Set<UInt32>] {
        @inline(__always) _read { yield storage.stickyChangedEdges }
        @inline(__always) _modify { yield &storage.stickyChangedEdges }
    }
    var offsetIndirects: [UInt32: (offset: Int, size: Int)] {
        @inline(__always) _read { yield storage.offsetIndirects }
        @inline(__always) _modify { yield &storage.offsetIndirects }
    }
    var indirectRanges: [UInt32: (offset: Int, size: Int)] {
        @inline(__always) _read { yield storage.indirectRanges }
        @inline(__always) _modify { yield &storage.indirectRanges }
    }
    var offsetFieldReaders: [UInt32: () -> Any] {
        @inline(__always) _read { yield storage.offsetFieldReaders }
        @inline(__always) _modify { yield &storage.offsetFieldReaders }
    }
    var offsetMemberComparators: [UInt32: (Any, Any) -> Bool] {
        @inline(__always) _read { yield storage.offsetMemberComparators }
        @inline(__always) _modify { yield &storage.offsetMemberComparators }
    }
    var indirectsWithOffsetInChain: Set<UInt32> {
        @inline(__always) _read { yield storage.indirectsWithOffsetInChain }
        @inline(__always) _modify { yield &storage.indirectsWithOffsetInChain }
    }
    var isInvalidating: Bool {
        @inline(__always) get { storage.isInvalidating }
        @inline(__always) set { storage.isInvalidating = newValue }
    }
    var deferringSubgraphInvalidationDepth: Int {
        @inline(__always) get { storage.deferringSubgraphInvalidationDepth }
        @inline(__always) set { storage.deferringSubgraphInvalidationDepth = newValue }
    }
    var frames: [UpdateFrame] {
        @inline(__always) _read { yield storage.frames }
        @inline(__always) _modify { yield &storage.frames }
    }
    var nestedUpdateDepth: Int {
        @inline(__always) get { storage.nestedUpdateDepth }
        @inline(__always) set { storage.nestedUpdateDepth = newValue }
    }
    /// The deepest nesting reached since the graph was created.
    public internal(set) var maxNestedUpdateDepth: Int {
        @inline(__always) get { storage.maxNestedUpdateDepth }
        @inline(__always) set { storage.maxNestedUpdateDepth = newValue }
    }
    /// Stack that a nested rule update must leave free; see ``nestedUpdateWouldExhaustStack()``.
    var stackMarginBytes: Int {
        @inline(__always) get { storage.stackMarginBytes }
        @inline(__always) set { storage.stackMarginBytes = newValue }
    }
    @usableFromInline var evaluatingNode: UInt32 {
        @inline(__always) get { storage.evaluatingNode }
        @inline(__always) set { storage.evaluatingNode = newValue }
    }
    /// The context of the ``StatefulRule`` whose `updateValue()` is running (what `StatefulRule.context` returns).
    var activeRuleContext: Any? {
        @inline(__always) get { storage.activeRuleContext }
        @inline(__always) set { storage.activeRuleContext = newValue }
    }
    /// When each attribute that carries flags got them (the moment they went from none to some), which sets the order `forEach` visits them in.
    var flagMarkSequence: [UInt32: UInt64] {
        @inline(__always) _read { yield storage.flagMarkSequence }
        @inline(__always) _modify { yield &storage.flagMarkSequence }
    }
    var flagMarkCounter: UInt64 {
        @inline(__always) get { storage.flagMarkCounter }
        @inline(__always) set { storage.flagMarkCounter = newValue }
    }
    /// The identifier native AttributeGraph would give the attribute: where its node sits in the page table of the graph (`ver35`, `ver36`).
    func nativeOffset(of attribute: AnyAttribute) -> UInt32 { table.nativeOffsets[Int(attribute.id.index)] }

    func pageOfNewNode(_ box: NodeBox, in subgraph: UInt32) -> (page: UInt32, offset: UInt32) {
        let (size, alignment) = box.layoutOfBody(in: &storage.nativeLayouts)
        let mask = max(alignment, 1) - 1
        let node = subgraphs.allocateInZoneNative(of: subgraph, size: ((28 + mask) & ~mask) + size, alignment: alignment)
        if box.allocatesValueAtCreation {
            // An input: its value follows the node, aligned to the value; it may start another page (oracle `ver25`, inputs of 24, 32 and 64 bytes).
            let value = box.layoutOfValue(in: &storage.nativeLayouts)
            _ = subgraphs.allocateInZone(of: subgraph, size: value.size, alignment: value.alignment)
        }
        return node
    }

    /// Runs `body` with `context` as the running stateful rule's context, restoring the previous one afterwards.
    func withActiveContext<Value>(_ context: RuleContext<Value>, _ body: () -> Void) {
        let previous = activeRuleContext
        activeRuleContext = context
        defer { activeRuleContext = previous }
        body()
    }
    var isResumingStep: Bool {
        @inline(__always) get { storage.isResumingStep }
        @inline(__always) set { storage.isResumingStep = newValue }
    }
    /// Number of times a rule has been executed (recalculations) since the graph was created.
    public internal(set) var recalculationCount: Int {
        @inline(__always) get { storage.recalculationCount }
        @inline(__always) set { storage.recalculationCount = newValue }
    }
    var transactionCount: UInt64 {
        @inline(__always) get { storage.transactionCount }
        @inline(__always) set { storage.transactionCount = newValue }
    }
    var updateCount: UInt64 {
        @inline(__always) get { storage.updateCount }
        @inline(__always) set { storage.updateCount = newValue }
    }
    var mainThreadHandler: ((() -> Void) -> Void)? {
        @inline(__always) get { storage.mainThreadHandler }
        @inline(__always) set { storage.mainThreadHandler = newValue }
    }
    var mainHandlerPasses: UInt64 {
        @inline(__always) get { storage.mainHandlerPasses }
        @inline(__always) set { storage.mainHandlerPasses = newValue }
    }
    var outputWrites: Set<UInt32> {
        @inline(__always) _read { yield storage.outputWrites }
        @inline(__always) _modify { yield &storage.outputWrites }
    }
    var outputScratch: [AnyObject] {
        @inline(__always) _read { yield storage.outputScratch }
        @inline(__always) _modify { yield &storage.outputScratch }
    }
    var changeCount: UInt64 {
        @inline(__always) get { storage.changeCount }
        @inline(__always) set { storage.changeCount = newValue }
    }
    var createdNodeCount: UInt64 {
        @inline(__always) get { storage.createdNodeCount }
        @inline(__always) set { storage.createdNodeCount = newValue }
    }
    var countsUpdateOnNextRule: Bool {
        @inline(__always) get { storage.countsUpdateOnNextRule }
        @inline(__always) set { storage.countsUpdateOnNextRule = newValue }
    }
    var graphCounterID: UInt64 { @inline(__always) get { storage.graphCounterID } }
    var needsUpdateFlag: Bool {
        @inline(__always) get { storage.needsUpdateFlag }
        @inline(__always) set { storage.needsUpdateFlag = newValue }
    }
    var dirtyStack: [UInt32] {
        @inline(__always) _read { yield storage.dirtyStack }
        @inline(__always) _modify { yield &storage.dirtyStack }
    }
    var pendingNotifications: [UInt32] {
        @inline(__always) _read { yield storage.pendingNotifications }
        @inline(__always) _modify { yield &storage.pendingNotifications }
    }
    var observers: [UInt32: [Observer]] {
        @inline(__always) _read { yield storage.observers }
        @inline(__always) _modify { yield &storage.observers }
    }
    var nextObserverID: Int {
        @inline(__always) get { storage.nextObserverID }
        @inline(__always) set { storage.nextObserverID = newValue }
    }
    var batchDepth: Int {
        @inline(__always) get { storage.batchDepth }
        @inline(__always) set { storage.batchDepth = newValue }
    }
    var isFlushing: Bool {
        @inline(__always) get { storage.isFlushing }
        @inline(__always) set { storage.isFlushing = newValue }
    }

    #if DEBUG && !SAG_UNCHECKED
    var owningThread: UInt64 { @inline(__always) get { storage.owningThread } }
    #endif

    /// Number of live attributes.
    public var nodeCount: Int { storage.table.liveCount }

    /// The deadline in effect (set by ``withDeadline(_:_:)``), or `nil` when none is.
    public internal(set) var deadline: ContinuousClock.Instant? {
        @inline(__always) get { storage.deadline }
        @inline(__always) set { storage.deadline = newValue }
    }

    /// Creates an empty graph with a root subgraph and its default context.
    public init() {
        let storage = GraphStorage()
        let ctx = GraphContext(
            storage: storage, id: 0, contextID: storage.graphCounterID + 1,
            subgraphContext: SubgraphContext(rawValue: SubgraphTable.defaultContext)
        )
        storage.defaultContextRef = ctx
        storage.updateContexts.append(WeakGraphContext(value: ctx))
        self.storage = storage
        self.activeContext = ctx
        self.rootSubgraph = storage.rootSubgraph
        storage.primaryHandle = self
    }

    /// Internal initializer for shared graph handles (`Graph(shared:)`).
    init(sharedStorage storage: GraphStorage, context: GraphContext, rootSubgraph: Subgraph) {
        self.storage = storage
        self.activeContext = context
        self.rootSubgraph = rootSubgraph
        storage.contextHandles[context.subgraphContext.rawValue] = GraphStorage.WeakGraphHandle(value: self)
    }

    /// Short-lived internal view over `storage` used when all public handles have already begun deallocating.
    init(internalViewOf storage: GraphStorage) {
        self.storage = storage
        self.activeContext = nil
        self.rootSubgraph = storage.rootSubgraph
    }

    deinit {
        if let ctx = activeContext {
            if !isInvalidated {
                ctx.invalidate()
            }
            storage.contextHandles.removeValue(forKey: ctx.subgraphContext.rawValue)
        }
    }

    /// Stops the program in debug builds if the graph is used from another thread than the one that created it.
    @inline(__always)
    @usableFromInline
    func assertOwnThread() {
        #if DEBUG && !SAG_UNCHECKED
        precondition(isOnOwningThread, "a Graph must be used from the thread that created it")
        #endif
    }

    #if DEBUG && !SAG_UNCHECKED
    /// Whether the calling thread is the one that created the graph (debug builds only).
    var isOnOwningThread: Bool { currentThreadToken() == owningThread }
    #endif

    // MARK: Subgraphs

    var nextSubgraphContextID: UInt32 {
        @inline(__always) get { storage.nextSubgraphContextID }
        @inline(__always) set { storage.nextSubgraphContextID = newValue }
    }

    /// Creates a new invalidation context distinct from the root subgraph's default context.
    public func makeSubgraphContext() -> SubgraphContext {
        assertOwnThread()
        precondition(!isInvalidated, "invalidated graph")
        precondition(storage.nextSubgraphContextID != UInt32.max, "makeSubgraphContext: context ID space exhausted")
        let id = storage.nextSubgraphContextID
        storage.nextSubgraphContextID += 1
        if activeContext != nil {
            storage.contextHandles[id] = GraphStorage.WeakGraphHandle(value: self)
        }
        return SubgraphContext(rawValue: id)
    }

    /// Returns the invalidation context of `subgraph`.
    public func context(of subgraph: Subgraph) -> SubgraphContext {
        assertOwnThread()
        precondition(!isInvalidated, "invalidated graph")
        let owner = storageGraph
        precondition(owner.subgraphs.isLive(subgraph.id), "context(of:): the subgraph was invalidated")
        return SubgraphContext(rawValue: owner.subgraphs.context(of: subgraph.id.index))
    }

    /// Creates a subgraph as a child of `parent` (by default the current subgraph). Attributes created while it is
    /// current belong to it, and it dies with its parent when they share the same invalidation context.
    public func makeSubgraph(parent: Subgraph? = nil, context: SubgraphContext? = nil) -> Subgraph {
        assertOwnThread()
        precondition(!isInvalidated, "invalidated graph")
        let owner = parent?.id ?? currentSubgraph
        // A shared handle keeps no table of subgraphs: allocate directly in the storage graph without checking
        // `primary.isInvalidated`, because a shared handle stays live even after the primary handle is invalidated.
        return storageGraph.allocateSubgraph(parent: owner, context: context)
    }

    private func allocateSubgraph(parent owner: SubgraphID, context: SubgraphContext?) -> Subgraph {
        precondition(subgraphs.isLive(owner), "makeSubgraph: the parent subgraph was invalidated")
        precondition(!subgraphs.isFalling(index: owner.index), "makeSubgraph: the parent subgraph is being invalidated")
        return Subgraph(id: subgraphs.allocate(parent: owner, context: context?.rawValue))
    }

    /// Links `child` under `parent` in the subgraph DAG. Rejects self-links and cycles.
    ///
    /// Native `_AGSubgraphAddChild2` (`0x1b1a66950`) traps if `parent` was invalidated and is a no-op if `child` was
    /// already invalidated.
    func addChild(_ child: Subgraph, to parent: Subgraph, tag: UInt8 = 0) {
        assertOwnThread()
        precondition(child.id.graphTag == parent.id.graphTag, "child subgraph must have same graph")
        precondition(subgraphs.isLive(parent.id) && !subgraphs.isFalling(index: parent.id.index),
                     "addChild: the parent subgraph was invalidated")
        guard subgraphs.isLive(child.id), !subgraphs.isFalling(index: child.id.index) else { return }
        subgraphs.addChild(child.id.index, to: parent.id.index, tag: tag)
    }

    /// Unlinks `child` from `parent` in the subgraph DAG without invalidating `child`.
    func removeChild(_ child: Subgraph, from parent: Subgraph) {
        assertOwnThread()
        precondition(subgraphs.isLive(parent.id), "removeChild: the parent subgraph was invalidated")
        precondition(subgraphs.isLive(child.id), "removeChild: the child subgraph was invalidated")
        subgraphs.removeChild(child.id.index, from: parent.id.index)
    }

    /// Runs `body` with `subgraph` as the current one, so the attributes created inside belong to it.
    public func withCurrent<T>(_ subgraph: Subgraph, _ body: () -> T) -> T {
        assertOwnThread()
        // A shared handle keeps no table of subgraphs of its own: the primary graph has them.
        precondition(storageGraph.subgraphs.isLive(subgraph.id), "withCurrent: the subgraph was invalidated")
        precondition(!storageGraph.subgraphs.isFalling(index: subgraph.id.index), "withCurrent: the subgraph is being invalidated")
        let previous = storage.activeSubgraph
        storage.activeSubgraph = subgraph.id
        let previousVisible = ThreadLocalSubgraph.exchange(subgraph.id.rawValue)
        defer {
            storage.activeSubgraph = previous
            ThreadLocalSubgraph.exchange(previousVisible)
        }
        return body()
    }

    /// Number of live subgraphs, the root included.
    public var liveSubgraphCount: Int { storageGraph.subgraphs.liveCount }

    /// Whether the subgraph exists (it was not freed).
    func isLive(_ subgraph: Subgraph) -> Bool { storageGraph.subgraphs.isLive(subgraph.id) }

    /// Whether the subgraph is valid (it is alive and has not been invalidated).
    public func isValid(_ subgraph: Subgraph) -> Bool {
        assertOwnThread()
        return storageGraph.subgraphs.isLive(subgraph.id) && !storageGraph.subgraphs.isFalling(index: subgraph.id.index)
    }

    /// Whether `subgraph` is `other` or an ancestor of `other` in the subgraph DAG (`Subgraph.isAncestor(of:)` in
    /// native AttributeGraph).
    public func isAncestor(_ subgraph: Subgraph, of other: Subgraph) -> Bool {
        assertOwnThread()
        guard isValid(subgraph), isValid(other) else { return false }
        return storageGraph.subgraphs.isAncestor(subgraph.id.index, of: other.id.index)
    }

    /// Returns the caller-defined ``AttributeFlags`` attached to `attribute` (default `[]`).
    public func flags<Value>(of attribute: Attribute<Value>) -> AttributeFlags {
        flags(of: attribute.erased)
    }

    /// Returns the caller-defined ``AttributeFlags`` attached to `attribute` (default `[]`).
    public func flags(of attribute: AnyAttribute) -> AttributeFlags {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "flags(of:): the attribute is dead")
        return AttributeFlags(rawValue: table.flags[Int(attribute.id.index)])
    }

    /// Sets the caller-defined ``AttributeFlags`` attached to `attribute`.
    public func setFlags<Value>(_ flags: AttributeFlags, for attribute: Attribute<Value>) {
        setFlags(flags, for: attribute.erased)
    }

    /// Sets the caller-defined ``AttributeFlags`` attached to `attribute`.
    public func setFlags(_ flags: AttributeFlags, for attribute: AnyAttribute) {
        assertOwnThread()
        precondition(table.isLive(attribute.id), "setFlags(_:for:): the attribute is dead")
        let n = Int(attribute.id.index)
        if table.flags[n] == 0 && flags.rawValue != 0 {
            flagMarkCounter &+= 1
            flagMarkSequence[attribute.id.index] = flagMarkCounter
        }
        table.flags[n] = flags.rawValue
        subgraphs.addFlagSummary(flags.rawValue, on: table.owner(at: attribute.id.index))
        if flags.rawValue != 0 && (table.state[n] & NodeState.dirty) != 0 {
            subgraphs.markDirtyFlags(flags.rawValue, on: table.owner(at: attribute.id.index))
        }
    }

    /// Whether `subgraph` or any of its descendants has ever carried an attribute whose flags intersect `flags`
    /// (`Subgraph.intersects(flags:)` in native AttributeGraph). Native reads a summary that only grows: clearing a flag, unlinking a child
    /// or the death of a child does not reduce it, and a subgraph that waits to be invalidated still answers; one that was
    /// invalidated answers `false` [O, `ver8g`, `ver9a` to `ver9f`].
    public func intersects(_ subgraph: Subgraph, flags: AttributeFlags) -> Bool {
        assertOwnThread()
        guard isLive(subgraph), flags.rawValue != 0 else { return false }
        return (subgraphs.flagSummary[Int(subgraph.id.index)] & flags.rawValue) != 0
    }

    /// Whether `subgraph` or any of its valid descendant subgraphs owns a live **dirty** attribute whose flags
    /// intersect `flags` (`Subgraph.isDirty(flags:)` in native AttributeGraph).
    public func isDirty(_ subgraph: Subgraph, flags: AttributeFlags) -> Bool {
        assertOwnThread()
        guard isValid(subgraph), flags.rawValue != 0 else { return false }
        let i = Int(subgraph.id.index)
        return ((subgraphs.dirtyOwnFlags[i] | subgraphs.dirtyDescendantFlags[i]) & flags.rawValue) != 0
    }

    /// Calls `body` on every live attribute in `subgraph` and its valid descendant subgraphs whose flags intersect
    /// `flags`, visiting attributes within each subgraph in reverse creation order and child subgraphs in reverse
    /// creation order (`Subgraph.forEach(_:_:)` in native AttributeGraph).
    public func forEach(in subgraph: Subgraph, flags: AttributeFlags, _ body: (AnyAttribute) -> Void) {
        assertOwnThread()
        guard isValid(subgraph), flags.rawValue != 0 else { return }
        // When the summary of flags does not intersect, native leaves at once and delivers nothing (`ver6c`); when it does, it delivers
        // at the end even if no attribute is visited (`ver8c`).
        guard (subgraphs.flagSummary[Int(subgraph.id.index)] & flags.rawValue) != 0 else { return }
        // Native `Subgraph::apply` (the C function behind `forEach`) defers the invalidations asked for inside the callback and delivers
        // them, most recent first, when it ends (oracle scenarios `fup-e1`, `fup-c`; the Swift `Subgraph.apply(_:)` does not).
        deferringSubgraphInvalidationDepth += 1
        defer {
            deferringSubgraphInvalidationDepth -= 1
            if evaluatingNode == Graph.noNode && !deferredInvalidations.isEmpty { flushDeferredInvalidations() }
            runCachePass()
        }
        // Native does not go down into a child that lives in another context, nor into what is below it, although `intersects` counts it
        // (`ver16`, seed 5022; `Subgraph::apply`).
        let startContext = subgraphs.context(of: subgraph.id.index)
        for sgIndex in subgraphs.reverseCreationSubgraphOrder(from: subgraph.id.index, context: startContext) {
            // Native keeps the attributes of a subgraph in pages of 12 (`ver19b`: the same for `Int`, `String` and rules; the order starts to
            // differ at the 13th). It visits the newest page first, and inside a page the reverse of the order the flags were set (`ver15b`).
            let members = subgraphs.members[Int(sgIndex)]
            var matching: [(member: UInt32, page: UInt32, sequence: UInt64, position: Int)] = []
            for (creation, member) in members.enumerated() where table.isLive(index: member) {
                if (table.flags[Int(member)] & flags.rawValue) != 0 {
                    matching.append((member, table.pages[Int(member)], flagMarkSequence[member] ?? 0, members.count - creation))
                }
            }
            matching.sort {
                if $0.page != $1.page { return $0.page > $1.page }
                return $0.sequence != $1.sequence ? $0.sequence > $1.sequence : $0.position < $1.position
            }
            for entry in matching {
                let m = Int(entry.member)
                guard table.isLive(index: entry.member), (table.flags[m] & flags.rawValue) != 0 else { continue }
                body(AnyAttribute(id: AttributeID(index: entry.member, generation: table.generations[m])))
            }
        }
    }

    /// Updates dirty attributes whose flags intersect `flags`, gated by each subgraph's dirty flags.
    /// Matching flags are cleared before evaluating a subgraph so new invalidations can request another local pass.
    /// Descendants are scheduled iteratively, in reverse child order, and shared descendants are visited once.
    public func update(_ subgraph: Subgraph, flags: AttributeFlags = .all) {
        assertOwnThread()
        if isValid(subgraph), hasAnyPendingUpdateCallback { flushUpdateCallbackIfReady() }
        // Native delivers pending invalidations even when there is nothing to update.
        defer { runCachePass() }
        defer { if evaluatingNode == Graph.noNode && !deferredInvalidations.isEmpty { flushDeferredInvalidations() } }
        guard isValid(subgraph), flags.rawValue != 0 else { return }
        let requested = flags.rawValue
        let root = Int(subgraph.id.index)
        guard (subgraphs.dirtyOwnFlags[root] | subgraphs.dirtyDescendantFlags[root]) & requested != 0 else { return }
        withoutUpdate {
            var stack = [subgraph.id]
            var scheduled: Set<SubgraphID> = [subgraph.id]
            while let id = stack.popLast() {
                guard subgraphs.isLive(id), !subgraphs.isFalling(index: id.index) else { continue }
                let sg = Int(id.index)
                while subgraphs.isLive(id), !subgraphs.isFalling(index: id.index),
                      subgraphs.dirtyOwnFlags[sg] & requested != 0 {
                    subgraphs.dirtyOwnFlags[sg] &= ~requested
                    // Capture the dirty candidates before running any rule. IDs protect against slot reuse.
                    let candidates = subgraphs.members[sg].reversed().compactMap { member -> AttributeID? in
                        let m = Int(member)
                        guard table.isLive(index: member), table.flags[m] & requested != 0,
                              table.state[m] & NodeState.dirty != 0 else { return nil }
                        return AttributeID(index: member, generation: table.generations[m])
                    }
                    for candidate in candidates {
                        guard subgraphs.isLive(id), !subgraphs.isFalling(index: id.index) else { break }
                        if table.isLive(candidate), table.state[Int(candidate.index)] & NodeState.dirty != 0 {
                            update(candidate.index)
                        }
                    }
                }
                guard subgraphs.isLive(id), !subgraphs.isFalling(index: id.index) else {
                    if !deferredInvalidations.isEmpty { flushDeferredInvalidations() }
                    continue
                }
                if subgraphs.dirtyDescendantFlags[sg] & requested != 0 {
                    subgraphs.dirtyDescendantFlags[sg] &= ~requested
                    for child in subgraphs.children(of: id.index) {
                        let c = Int(child)
                        let childID = subgraphs.id(at: child)
                        if !subgraphs.isFalling(index: child),
                           (subgraphs.dirtyOwnFlags[c] | subgraphs.dirtyDescendantFlags[c]) & requested != 0,
                           scheduled.insert(childID).inserted {
                            stack.append(childID)
                        }
                    }
                }
                // Preserve native delivery after every processed subgraph (fuzzer seed 4083).
                if !deferredInvalidations.isEmpty { flushDeferredInvalidations() }
            }
        }
    }

    /// The parent of a subgraph; `nil` for the root.
    func parent(of subgraph: Subgraph) -> Subgraph? {
        precondition(subgraphs.isLive(subgraph.id), "parent(of:): the subgraph was invalidated")
        return subgraphs.parent(of: subgraph.id).map(Subgraph.init(id:))
    }

    /// The children of a subgraph in creation order.
    func children(of subgraph: Subgraph) -> [Subgraph] {
        precondition(subgraphs.isLive(subgraph.id), "children(of:): the subgraph was invalidated")
        return subgraphs.children(of: subgraph.id.index).map { Subgraph(id: subgraphs.id(at: $0)) }
    }

    /// The subgraph that owns the attribute.
    func subgraph(of id: AttributeID) -> Subgraph {
        precondition(table.isLive(id), "subgraph(of:): the attribute is dead")
        let owner = table.owner(at: id.index)
        return Subgraph(id: SubgraphID(index: owner, generation: subgraphs.generations[Int(owner)]))
    }

    // MARK: Creating attributes

    /// Whether the ID names a live attribute.
    @usableFromInline func contains(_ id: AttributeID) -> Bool { table.isLive(id) }

    /// Creates a leaf attribute holding `value`, in the current subgraph.
    ///
    /// `@inlinable` so the node is built in the caller's specialization, with static types (see the closure form of `makeRule`).
    @inlinable
    public func makeInput<Value>(_ value: Value, comparison: ValuePolicy = .viewValue) -> Attribute<Value> {
        assertOwnThread()
        let node = InputNode(value: value, type: nodeType(comparison, for: Value.self))
        return Attribute(id: allocateInput(node))
    }

    /// What the nodes of `Value` under `comparison` share, resolved once per type by the graph's cache.
    @usableFromInline
    func nodeType<Value>(_ comparison: ValuePolicy, for type: Value.Type) -> NodeType<Value> {
        comparators.nodeType(comparison, for: Value.self)
    }

    /// What the outputs of a native rule (`Attribute(_:)`) in `mode` share. Native compares each new output with options
    /// `0x80000100 | mode` (`_AGGraphSetOutputValue`, `0x1b1a6e26c`), so in every mode the first comparison of the type in the
    /// process asks for the layout and compares bytes (`Results/LayoutCacheKey-2026-12-03`, `out2/` and `out4/`; mode 1:
    /// `Results/FieldLayout-2026-12-03`, `g-S30-r1`).
    func ruleOutputType<Value>(_ mode: ComparisonMode, for type: Value.Type) -> NodeType<Value> {
        comparators.nodeType(.ruleOutput(mode), coldMode: mode, for: Value.self)
    }

    /// The non-generic end of ``makeInput(_:comparison:)``.
    @usableFromInline
    func allocateInput(_ node: NodeBox) -> AttributeID {
        let id = allocate(node, state: NodeState.hasValue)
        changeCount &+= 1
        return id
    }

    /// The non-generic end of the closure form of `makeRule`.
    @usableFromInline
    func allocateRule(_ node: NodeBox) -> AttributeID {
        allocate(node, state: NodeState.isRule | NodeState.dirty | NodeState.pending)
    }

    /// The non-generic end of the `Rule`-type form of `makeRule`.
    @usableFromInline
    func allocateTypeRule(_ node: NodeBox) -> AttributeID {
        allocate(node, state: NodeState.isRule | NodeState.dirty)
    }

    /// Creates an indirect attribute that redirects to `source`, in the current subgraph.
    ///
    /// Reading the indirect attribute reads `source`; writing it writes to `source` (if the terminal source is an
    /// input). Its target can be redirected with ``setSource(_:for:)``.
    public func makeIndirect<Value>(_ source: Attribute<Value>) -> Attribute<Value> {
        makeIndirect(source, declaredSize: nil)
    }

    /// The form of ``makeIndirect(_:)`` that may state the size of the value the indirect projects
    /// (`AGGraphCreateIndirectAttribute2`). The node then compares the range `(accumulated offset, size)` of its source value; without a size
    /// every change of the source counts as a change of the indirect.
    func makeIndirect<Value>(_ source: Attribute<Value>, declaredSize: Int?) -> Attribute<Value> {
        assertOwnThread()
        precondition(table.isLive(source.id), "makeIndirect: the source attribute is dead")
        let s = Int(source.id.index)
        // Native `add_indirect_attribute` sets no dirty bit on the new node: inheriting the source's would cut dirty
        // propagation to readers once the source is brought up to date by a direct read.
        let initialState: UInt16 = NodeState.hasValue | NodeState.indirect
        let seenVersion = table.state[s] & NodeState.hasValue != 0 ? table.versions[s] : 0
        let id = allocate(IndirectNode<Value>(source: source.id, sourceSeenVersion: seenVersion), state: initialState)
        if rangeOf(source.id.index) != nil || indirectsWithOffsetInChain.contains(source.id.index) {
            indirectsWithOffsetInChain.insert(id.index)
        }
        if let size = declaredSize { registerDeclaredSize(size, of: id.index, over: source.id) }
        rebuildIndirectEdges(for: id.index)
        return Attribute(id: id)
    }

    /// Returns the attribute that `indirect` currently redirects to.
    @available(*, deprecated, message: "Use the Apple-named accessor on the attribute instead: `attribute.source`.")
    public func source<Value>(of indirect: Attribute<Value>) -> Attribute<Value> {
        Attribute(id: sourceImpl(of: indirect.erased).id)
    }

    /// Returns the attribute that `indirect` currently redirects to (untyped).
    @available(*, deprecated, message: "Use the Apple-named accessor on the attribute instead: `attribute.source`.")
    public func source(of indirect: AnyAttribute) -> AnyAttribute {
        sourceImpl(of: indirect)
    }

    /// The implementation behind ``source(of:)``, shared with `Attribute.source` (not deprecated).
    func sourceImpl(of indirect: AnyAttribute) -> AnyAttribute {
        assertOwnThread()
        precondition(table.isLive(indirect.id), "source(of:): the indirect attribute is dead")
        precondition(table.state[Int(indirect.id.index)] & NodeState.indirect != 0,
                     "source(of:): the attribute is not an indirect attribute")
        let box = table.box(at: indirect.id.index) as! AnyIndirectNode
        return AnyAttribute(id: box.source)
    }

    /// Redirects `indirect` to `newSource`.
    ///
    /// Setting the same source does nothing. Redirecting to a different attribute detaches the previous source and
    /// marks readers of `indirect` dirty and pending so they re-evaluate against `newSource` even when both hold equal
    /// values (matching native AttributeGraph).
    public func setSource<Value>(_ newSource: Attribute<Value>, for indirect: Attribute<Value>) {
        setSource(newSource.erased, for: indirect.erased)
    }

    /// Redirects `indirect` to `newSource` (untyped).
    public func setSource(_ newSource: AnyAttribute, for indirect: AnyAttribute) {
        assertOwnThread()
        precondition(indirect.id.graphTag == newSource.id.graphTag,
                     "attribute references can't cross graph namespaces")
        precondition(table.isLive(indirect.id), "setSource(_:for:): the indirect attribute is dead")
        precondition(table.isLive(newSource.id), "setSource(_:for:): the source attribute is dead")
        let index = indirect.id.index
        precondition(offsetFieldReaders[index] == nil,
                     "setSource(_:for:): cannot redirect an offset-field attribute")
        let n = Int(index)
        precondition(table.state[n] & NodeState.indirect != 0,
                     "setSource(_:for:): the attribute is not an indirect attribute")
        let box = table.box(at: index) as! AnyIndirectNode
        if box.source == newSource.id { return }

        // Reject cycles through chains of indirect attributes.
        var cursor = newSource.id
        while table.isLive(cursor), table.state[Int(cursor.index)] & NodeState.indirect != 0 {
            precondition(cursor.index != index,
                         "setSource(_:for:): cycle detected (an indirect attribute cannot redirect to itself)")
            guard let nextBox = table.box(at: cursor.index) as? AnyIndirectNode else { break }
            cursor = nextBox.source
        }
        precondition(cursor.index != index,
                     "setSource(_:for:): cycle detected (an indirect attribute cannot redirect to itself)")

        let oldVal: Any? = edgeComparators.isEmpty
            ? nil
            : resolveLiveIndirectNode(box.source).flatMap { resolvedValueIfAvailable(of: $0) }
        let newVal: Any? = edgeComparators.isEmpty
            ? nil
            : resolvedValueIfAvailable(of: resolveIndirectNode(newSource.id))

        // Native `indirect_attribute_set` never looks at the old source (it only drops what was recorded for it), so a source that died does not matter.
        let s = Int(newSource.id.index)
        box.source = newSource.id
        box.sourceSeenVersion = table.state[s] & NodeState.hasValue != 0 ? table.versions[s] : 0
        box.sourceRedirected = true
        rebuildIndirectEdges(for: index)

        let rootParentHasOffset = rangeOf(newSource.id.index) != nil || indirectsWithOffsetInChain.contains(newSource.id.index)
        var indQueue: [(node: UInt32, parentHasOffset: Bool)] = [(index, rootParentHasOffset)]
        var indVisited: Set<UInt32> = [index]
        var indHead = 0
        while indHead < indQueue.count {
            let (cur, parentHasOffset) = indQueue[indHead]
            indHead += 1
            let curHasOffset = rangeOf(cur) != nil || parentHasOffset
            if curHasOffset {
                indirectsWithOffsetInChain.insert(cur)
            } else {
                indirectsWithOffsetInChain.remove(cur)
            }
            for dep in table.outputs[Int(cur)] where table.state[Int(dep)] & NodeState.indirect != 0 {
                if indVisited.insert(dep).inserted { indQueue.append((dep, curHasOffset)) }
            }
        }

        globalVersion &+= 1
        table.versions[n] &+= 1
        let depDirty = box.dependency.map { table.isLive($0) && table.state[Int($0.index)] & NodeState.dirty != 0 } ?? false
        if table.state[s] & NodeState.dirty != 0 || depDirty {
            table.state[n] |= NodeState.dirty
        } else {
            table.state[n] &= ~NodeState.dirty
        }
        markChangedEdges(of: index)
        if table.state[n] & NodeState.observed != 0 { queueNotification(index) }
        // Native `indirect_attribute_set` (`0x1b1a55ad8`) calls `mark_changed` with a null type, so redirecting an
        // indirect always flags downstream offset/range readers as changed even when the projected field happens to
        // match (verified in probe `o7` `indRedirSame`). Swift-only `edgeComparators` still compare old vs new values.
        evaluateRedirectComparators(for: index, oldValue: oldVal, newValue: newVal)
        for dependent in table.outputs[n] {
            if edgeComparators[dependent]?[index] != nil,
               stickyChangedEdges[dependent]?.contains(index) != true {
                continue
            }
            table.state[Int(dependent)] |= NodeState.pending
        }
        propagateDirty(from: index)
        flushNotifications()
    }

    /// Resets `indirect` back to the initial source attribute it was created with, or to `AttributeID.nil` if the
    /// initial source is no longer live (matching `IndirectAttribute.resetSource()` / `AG::Graph::indirect_attribute_reset`
    /// in native AttributeGraph).
    public func resetSource<Value>(for indirect: Attribute<Value>) {
        assertOwnThread()
        precondition(table.isLive(indirect.id), "resetSource(for:): the indirect attribute is dead")
        let index = indirect.id.index
        precondition(offsetFieldReaders[index] == nil,
                     "resetSource(for:): cannot reset an offset-field attribute")
        let n = Int(index)
        precondition(table.state[n] & NodeState.indirect != 0,
                     "resetSource(for:): the attribute is not an indirect attribute")
        let box = table.box(at: index) as! IndirectNode<Value>
        if table.isLive(box.initialSource) {
            setSource(Attribute(id: box.initialSource), for: indirect)
            return
        }
        box.source = AttributeID.nil
        box.sourceSeenVersion = 0
        box.sourceRedirected = false
        rebuildIndirectEdges(for: index)
        if rangeOf(index) == nil {
            indirectsWithOffsetInChain.remove(index)
        }
        table.state[n] |= NodeState.dirty
        markChangedEdges(of: index)
        markStickyEdgesThroughIndirects(from: index)
        if table.state[n] & NodeState.observed != 0 { queueNotification(index) }
        propagateDirty(from: index)
        flushNotifications()
    }

    /// Returns the optional producer dependency attached to `indirect` (`IndirectAttribute.dependency` in native
    /// AttributeGraph).
    public func dependency<Value>(of indirect: Attribute<Value>) -> AnyAttribute? {
        assertOwnThread()
        precondition(table.isLive(indirect.id), "dependency(of:): the indirect attribute is dead")
        precondition(table.state[Int(indirect.id.index)] & NodeState.indirect != 0,
                     "dependency(of:): the attribute is not an indirect attribute")
        let box = table.box(at: indirect.id.index) as! IndirectNode<Value>
        guard let dep = box.dependency, table.isLive(dep) else { return nil }
        return AnyAttribute(id: dep)
    }

    /// Attaches or detaches an optional producer `dependency` in the same subgraph to `indirect`
    /// (`IndirectAttribute.dependency` in native AttributeGraph).
    ///
    /// When `dependency` becomes dirty, `indirect` and its readers become dirty; when a reader pulls `indirect`,
    /// `dependency` updates before `indirect`'s `source`. If `dependency` finishes without redirecting `indirect` and
    /// `source`'s value did not change, `indirect`'s version does not rise and downstream readers are cut.
    public func setDependency<Value>(_ dependency: AnyAttribute?, for indirect: Attribute<Value>) {
        setDependencyErased(dependency, forID: indirect.id)
    }

    func setDependencyErased(_ dependency: AnyAttribute?, forID id: AttributeID) {
        assertOwnThread()
        precondition(table.isLive(id), "setDependency(_:for:): the indirect attribute is dead")
        let index = id.index
        precondition(offsetFieldReaders[index] == nil,
                     "setDependency(_:for:): cannot set dependency on an offset-field attribute")
        let n = Int(index)
        precondition(table.state[n] & NodeState.indirect != 0,
                     "not an indirect attribute: \(id.rawValue)")
        if let dep = dependency {
            precondition(dep.id.graphTag == id.graphTag,
                         "indirect dependencies can't cross graph namespaces")
            precondition(table.isLive(dep.id), "indirect dependencies must be attributes")
            precondition(dep.id.index != index, "setDependency(_:for:): an indirect attribute cannot depend on itself")
            precondition(table.owner(at: dep.id.index) == table.owner(at: index),
                         "indirect dependencies must share a subgraph with their attribute")
        }
        let box = table.box(at: index) as! AnyIndirectNode
        if box.dependency == dependency?.id { return }
        box.dependency = dependency?.id
        rebuildIndirectEdges(for: index)

        let srcDirty = table.isLive(box.source) && table.state[Int(box.source.index)] & NodeState.dirty != 0
        let depDirty = box.dependency.map { table.isLive($0) && table.state[Int($0.index)] & NodeState.dirty != 0 } ?? false
        if srcDirty || depDirty {
            if table.state[n] & NodeState.dirty == 0 {
                table.state[n] |= NodeState.dirty
                if table.state[n] & NodeState.observed != 0 { queueNotification(index) }
                propagateDirty(from: index)
                flushNotifications()
            }
        } else {
            table.state[n] &= ~NodeState.dirty
        }
    }

    /// Creates a rule attribute from a type that conforms to ``Rule``, in the current subgraph. The rule runs lazily.
    @inlinable
    public func makeRule<R: Rule>(_ rule: R, comparison: ValuePolicy = .viewValue) -> Attribute<R.Value> {
        assertOwnThread()
        let type = nodeType(comparison, for: R.Value.self)
        return Attribute(id: allocateTypeRule(TypeRuleNode(rule: rule, type: type)))
    }

    /// Creates a rule attribute from a closure, in the current subgraph. The closure runs lazily.
    ///
    /// `@inlinable` so the node, and the function that stores each result of the rule, are built in the caller's
    /// specialization: compiled once here, generic, they asked the runtime for type metadata on every rule created and
    /// on every run (13 % of the `fan-out` profile) [O].
    @inlinable
    public func makeRule<Value>(_ body: @escaping () -> Value, comparison: ValuePolicy = .viewValue) -> Attribute<Value> {
        assertOwnThread()
        let type = nodeType(comparison, for: Value.self)
        if type.runClosureRule == nil {
            // Built here, in the caller's specialization: a closure without captures, so it costs no allocation.
            type.runClosureRule = { box in
                let node = unsafeDowncast(box, to: ClosureRuleNode<Value>.self)
                return node.store(node.body())
            }
        }
        return Attribute(id: allocateRule(ClosureRuleNode(body: body, type: type)))
    }

    /// Creates a stateful rule from a type that conforms to ``StatefulRule``, in the current subgraph.
    public func makeStatefulRule<R: StatefulRule>(_ rule: R, comparison: ValuePolicy = .viewValue) -> Attribute<R.Value> {
        assertOwnThread()
        let id = allocate(StatefulRuleNode(rule: rule, type: comparators.nodeType(comparison, for: R.Value.self)),
                          state: NodeState.isRule | NodeState.dirty | NodeState.stateful)
        return Attribute(id: id)
    }

    /// Creates a stateful rule from a closure, in the current subgraph. `initialValue` is the value before the first run.
    public func makeStatefulRule<Value>(initialValue: Value? = nil, comparison: ValuePolicy = .viewValue,
                                        _ body: @escaping (inout RuleContext<Value>) -> Void) -> Attribute<Value> {
        assertOwnThread()
        let id = allocate(ClosureStatefulRuleNode(initialValue: initialValue, body: body,
                                                  type: comparators.nodeType(comparison, for: Value.self)),
                          state: NodeState.isRule | NodeState.dirty | NodeState.stateful)
        return Attribute(id: id)
    }

    func allocate(_ box: NodeBox, state: UInt16) -> AttributeID {
        precondition(ThreadLocalSubgraph.get() != ThreadLocalSubgraph.cleared,
                     "attempting to create attribute with no subgraph")
        precondition(subgraphs.isLive(currentSubgraph), "the current subgraph was invalidated")
        precondition(!subgraphs.isFalling(index: currentSubgraph.index), "the current subgraph is being invalidated")
        if storage.recyclingNode != Graph.noNode { return reuseCachedNode(with: box) }
        let placed = pageOfNewNode(box, in: currentSubgraph.index)
        let id = table.allocate(owner: currentSubgraph.index, box: box, state: state, version: 1, nativeOffset: placed.offset)
        table.pages[Int(id.index)] = placed.page
        createdNodeCount &+= 1
        subgraphs.add(member: id.index, to: currentSubgraph)
        return id
    }

    /// Puts the body of a new cache entry in the node of the entry it takes over, as native `Subgraph::cache_fetch` (15.8.3
    /// `0x1b1a5d7b0`) does with `Node::update_self` after `Graph::remove_all_inputs`: the node keeps its identifier, value, flags and the
    /// room of its edge vectors, and is marked dirty and pending (`state |= 3`) [O] (`CacheRecyclingTests`). No node is made.
    private func reuseCachedNode(with box: NodeBox) -> AttributeID {
        let node = storage.recyclingNode
        storage.recyclingNode = Graph.noNode
        box.adoptValue(of: table.box(at: node))
        table.replaceBox(at: node, with: box)
        table.state[Int(node)] |= NodeState.dirty | NodeState.pending
        return AttributeID(index: node, generation: table.generations[Int(node)])
    }

    private func resolvedValueIfAvailable(of resolvedIndex: UInt32) -> Any? {
        guard table.isLive(index: resolvedIndex),
              table.state[Int(resolvedIndex)] & NodeState.hasValue != 0 else { return nil }
        if let reader = offsetFieldReaders[resolvedIndex] {
            return reader()
        }
        return table.box(at: resolvedIndex).boxedValue()
    }

    @usableFromInline func typedNode<Value>(_ attribute: Attribute<Value>) -> TypedNode<Value> {
        let box = table.box(at: attribute.id.index)
        #if DEBUG && !SAG_UNCHECKED
        guard let node = box as? TypedNode<Value> else {
            preconditionFailure("the attribute does not hold a value of type \(Value.self)")
        }
        return node
        #else
        return unsafeDowncast(box, to: TypedNode<Value>.self)
        #endif
    }
}

extension Attribute {
    /// The value of the attribute, read from the graph whose rule is running on this thread.
    ///
    /// Reading inside a rule records a dependency. Outside a rule the graph is the attribute's own and the read records
    /// nothing (measured on macOS 15.8, oracle scenarios `hueco-b2` to `hueco-b6` and `hueco-b11`).
    ///
    /// Setting it is ``setValue(_:)`` without its result, as in native AttributeGraph, whose setter calls the same
    /// `AGGraphSetValue` and drops the `Bool` (15.8.3, `0x1b1a75640`): the same writes go through and the same ones stop.
    @inlinable
    public var value: Value {
        get {
            guard let graph = ThreadLocalGraph.current() else { return valueOutsideRule() }
            guard let box = graph.beginRuleRead(id) else { return graph.read(self) }
            return graph.finishRead(box, as: Value.self)
        }
        nonmutating set { setValue(newValue) }
    }
}

extension Attribute {
    @usableFromInline
    func valueOutsideRule() -> Value {
        guard let graph = GraphRegistry.graph(forTag: id.graphTag) else {
            preconditionFailure("Attribute.value: the graph of the attribute was released")
        }
        return graph.value(of: self)
    }
}
