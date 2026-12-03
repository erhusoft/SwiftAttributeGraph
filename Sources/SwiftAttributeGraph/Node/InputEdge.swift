/// An input edge of a rule: which attribute it read and the version of that attribute it saw.
///
/// Edges are kept sorted by ascending `source` slot index, matching native AttributeGraph.
struct InputEdge {
    private static let prefetched: UInt8 = 1 << 0
    private static let unprefetched: UInt8 = 1 << 1
    private static let modes = prefetched | unprefetched
    private static let readShift = 2
    private static let readModes = modes << readShift
    private static let unprefetchedFirst: UInt8 = 1 << 4
    private static let forcedChange: UInt8 = 1 << 5

    var source: UInt32
    var seenVersion: UInt32
    /// Set by `Graph.inputValue(of:for:)` so an edge recorded outside a rule survives one evaluation before pruning.
    var keepForNextPrune: Bool = false
    /// For stateful rules: whether the source's version differed from `seenVersion` when the rule's run began.
    /// A new edge counts as changed.
    var changed: Bool = true
    /// Packs input options and read flags to keep the edge at 16 bytes. Native can keep two edges to one source,
    /// one per option. The engine keeps both options in one edge and preserves their update order.
    private var flags: UInt8

    init(source: UInt32, seenVersion: UInt32, keepForNextPrune: Bool = false,
         positionInOutputs: UInt32, unprefetched: Bool = false) {
        self.source = source
        self.seenVersion = seenVersion
        self.keepForNextPrune = keepForNextPrune
        self.positionInOutputs = positionInOutputs
        let mode = unprefetched ? Self.unprefetched : Self.prefetched
        flags = mode | (mode << Self.readShift)
    }

    /// Whether either option was read in the current run. Unread options are pruned afterwards.
    var read: Bool {
        get { flags & Self.readModes != 0 }
        set {
            flags &= ~Self.readModes
            if newValue { flags |= (flags & Self.modes) << Self.readShift }
        }
    }

    /// Set by `addInput` when the consumer is dirty at that moment: the next run sees the edge as changed whatever the version says (native flags the
    /// edge with the dirty bit of the node, decompiled `Graph::add_input`).
    var forcedChanged: Bool {
        get { flags & Self.forcedChange != 0 }
        set { flags = newValue ? flags | Self.forcedChange : flags & ~Self.forcedChange }
    }

    var prefetchesSource: Bool { flags & Self.prefetched != 0 }
    var checksBeforePrefetch: Bool {
        flags & Self.unprefetched != 0 && (!prefetchesSource || flags & Self.unprefetchedFirst != 0)
    }

    mutating func recordRead(unprefetched: Bool) {
        let mode = unprefetched ? Self.unprefetched : Self.prefetched
        if flags & mode == 0 { setFirstOption(unprefetched: unprefetched) }
        flags |= mode | (mode << Self.readShift)
    }

    mutating func addOption(unprefetched: Bool) {
        let mode = unprefetched ? Self.unprefetched : Self.prefetched
        if flags & mode == 0 { flags |= mode | (mode << Self.readShift) }
        setFirstOption(unprefetched: unprefetched)
    }

    private mutating func setFirstOption(unprefetched: Bool) {
        if unprefetched { flags |= Self.unprefetchedFirst }
        else { flags &= ~Self.unprefetchedFirst }
    }

    mutating func finishRun() {
        if flags & Self.modes == Self.modes {
            let seenModes = (flags & Self.readModes) >> Self.readShift
            flags = (flags & ~Self.modes) | seenModes
        }
        changed = false
        // An external read made while this run was active (`recordExternalRead` from a nested rule) set these for "the next
        // run"; native clears the edge bits `0x8`/`0x10` when the current run ends (`UpdateStack::update`), so they end here.
        // Between runs they are already clear: `beginRun` consumes them.
        keepForNextPrune = false
        forcedChanged = false
    }
    /// The position of this node (the consumer) in `outputs[source]`. Kept up to date by `removeOutput`
    /// (swap-with-last) so edge removal is O(1) instead of O(degree). Set by `recordRead`.
    var positionInOutputs: UInt32 = Graph.noNode
}
