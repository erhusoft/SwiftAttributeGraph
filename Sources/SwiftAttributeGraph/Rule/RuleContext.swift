/// What a ``StatefulRule`` sees while it runs: its value so far and which inputs changed since its previous run.
///
/// "Changed" means the version of the source differs from the one the rule saw the last time it ran. An attribute the
/// rule reads for the first time counts as changed, and so does every input on the first run. The context lives for one
/// call of `updateValue` and must not be kept.
public struct RuleContext<Value> {
    private unowned(unsafe) var graph: Graph
    private var node: UInt32
    /// The value the attribute stands on when its node has none yet (the `initialValue` of a closure rule). Native
    /// `RuleContext` keeps nothing: reads and writes go to the value of the node that is evaluating.
    private let fallback: Value?

    init(graph: Graph, node: UInt32, value: Value?) {
        self.graph = graph
        self.node = node
        self.fallback = value
    }

    /// Creates a rule context referencing `attribute` directly (`RuleContext.init(attribute:)`).
    public init(attribute: Attribute<Value>) {
        guard let graph = GraphRegistry.graph(forTag: attribute.id.graphTag) else {
            preconditionFailure("RuleContext created after graph was released")
        }
        precondition(graph.table.isLive(attribute.id), "RuleContext: the attribute is dead")
        self.graph = graph
        self.node = attribute.id.index
        // Only refers to the attribute: it neither reads nor evaluates it, so a rule that builds a context for itself does
        // not read itself (oracle scenario `cov79-a-unsafe-cast`).
        self.fallback = nil
    }

    /// The attribute that owns this context (`RuleContext.attribute`).
    public var attribute: Attribute<Value> {
        get {
            Attribute<Value>(id: AttributeID(index: node, generation: graph.table.generations[Int(node)]))
        }
        set {
            // Native only moves the attribute id the context holds (`0x1b1a7b5fc`): `update(body:)`, `changedValue` and
            // `valueAndFlags` of this copy then act for the new attribute, while `value` and `hasValue` keep going to the
            // node that is evaluating. The other copies of the context are untouched (measured, Debug and Release).
            guard let newGraph = GraphRegistry.graph(forTag: newValue.id.graphTag) else {
                preconditionFailure("RuleContext: attribute is dead")
            }
            precondition(newGraph.contains(newValue.id), "RuleContext: attribute is dead")
            graph = newGraph
            node = newValue.id.index
        }
    }

    /// The value of the node that is evaluating: the previous one when the rule starts, then what has been written. A write
    /// that differs from it flags the readers as changed at that moment, and the last write wins, whichever context made it.
    public var value: Value {
        get {
            guard let current = Self.liveValue(fallback: fallback) else {
                preconditionFailure("RuleContext.value: the rule has no value yet (first run without an initialValue)")
            }
            return current
        }
        nonmutating set {
            let (graph, node, box) = Self.evaluatingBox(writing: true)
            if box.store(newValue) { graph.outputWrites.insert(node) }
        }
    }

    /// The value a first run without a write leaves in the node.
    var initialFallback: Value? { fallback }

    /// Whether the attribute has a value to read: false only on a first run without an `initialValue`.
    public var hasValue: Bool { Self.liveValue(fallback: fallback) != nil }

    /// Native `RuleContext` has no state of its own: `value` and `hasValue` call `_AGGraphGetOutputValue` and the setter
    /// `_AGGraphSetOutputValue`, which look at the top frame of the thread's update stack and stop the program when there
    /// is none (`"no attribute updating"`, also inside `withoutUpdate`) or when its node is not evaluating
    /// (`"writing attribute that is not evaluating"` / `"attribute is not evaluating"`; `UpdateStack::update` marks the node,
    /// `AGGraphWithUpdate` does not). `_AGGraphSetOutputValue` stores into that node at once and flags the readers changed
    /// if the value differs. Measured on macOS 15.8.3 in all combinations of context and operation.
    private static func evaluatingBox(writing: Bool) -> (Graph, UInt32, TypedNode<Value>) {
        guard let graph = ThreadLocalGraph.current(), graph.evaluatingNode != Graph.noNode else {
            preconditionFailure("no attribute updating")
        }
        let node = graph.evaluatingNode
        precondition(
            graph.table.state[Int(node)] & NodeState.evaluating != 0,
            writing ? "writing attribute that is not evaluating: \(node)" : "attribute is not evaluating: \(node)"
        )
        guard let box = graph.table.box(at: node) as? TypedNode<Value> else {
            preconditionFailure("invalid value type for attribute: \(node) (saw \(graph.table.box(at: node).valueType), expected \(Value.self))")
        }
        return (graph, node, box)
    }

    private static func liveValue(fallback: Value?) -> Value? {
        let (_, _, box) = evaluatingBox(writing: false)
        return box.value ?? fallback
    }

    /// Whether `attribute`, which the rule read in its previous run (or already in this one), changed. An attribute the
    /// rule never read gives `false` and does not become a dependency.
    @inline(__always)
    public func hasChanged<T>(_ attribute: Attribute<T>) -> Bool {
        precondition(graph.contains(attribute.id), "hasChanged: the attribute is dead")
        return graph.inputChanged(of: node, attribute: attribute)
    }

    /// Whether any input changed, except the ones listed. True on the first run.
    public func anyInputsChanged(excluding excluded: [AnyAttribute] = []) -> Bool {
        graph.anyInputChanged(of: node, excluding: excluded.map { $0.id.index })
    }

    /// Reads `attribute` (it becomes a dependency) and reports whether it changed since the previous run.
    public func changedValue<T>(of attribute: Attribute<T>, options: AGValueOptions = []) -> (value: T, changed: Bool) {
        graph.changedValue(of: attribute, for: node, options: options)
    }

    /// Runs `body` as part of this context's attribute: inside it the current attribute and the dependencies read are this
    /// attribute's, even when the body runs from another rule (`RuleContext.update(body:)` in native AttributeGraph; measured
    /// in two steps on macOS 15.8).
    public func update(body: () -> Void) {
        graph.withUpdate(node: node, body)
    }

    /// Reads `attribute` as a dependency of this rule and returns its value and flags (`RuleContext.valueAndFlags` in
    /// native AttributeGraph). The `changed` flag is the one ``changedValue(of:options:)`` reports.
    public func valueAndFlags<T>(of attribute: Attribute<T>, options: AGValueOptions = []) -> (value: T, flags: AGChangedValueFlags) {
        graph.valueAndFlags(of: attribute, for: node, options: options)
    }

    /// Reads `weakAttribute` if its target is still alive and reports whether it changed, or returns `nil` if the weak
    /// attribute is empty or its target was freed.
    ///
    /// Local extension: native AttributeGraph has no `RuleContext.changedValue(of: WeakAttribute)` (neither the binary nor
    /// its `.swiftinterface`), so this is not native parity. It resolves the target and then behaves exactly like
    /// ``changedValue(of:options:)`` for that attribute (the edge goes to this context's attribute), as the
    /// `OptionalAttribute` overload does.
    public func changedValue<T>(of weakAttribute: WeakAttribute<T>) -> (value: T, changed: Bool)? {
        guard let attribute = graph.attribute(of: weakAttribute) else { return nil }
        return changedValue(of: attribute)
    }

    /// Reads `attribute` as a dependency of this rule (`RuleContext.subscript(Attribute)`).
    public subscript<T>(attribute: Attribute<T>) -> T {
        graph.contextValue(of: attribute, for: node)
    }

    /// Reads `weakAttribute` if live as a dependency of this context's attribute (`RuleContext.subscript(WeakAttribute)`):
    /// natively `_AGWeakAttributeGetAttribute`, then `_AGGraphGetInputValue(attribute, resolved, 0)` as the `Attribute`
    /// subscript does. An empty or dead weak returns `nil` without touching the graph.
    public subscript<T>(weakAttribute: WeakAttribute<T>) -> T? {
        guard let attribute = graph.attribute(of: weakAttribute) else { return nil }
        return graph.contextValue(of: attribute, for: node)
    }

    /// Reads `optionalAttribute` if present as a dependency of this context's attribute
    /// (`RuleContext.subscript(OptionalAttribute)`); `nil` returns `nil` without touching the graph.
    public subscript<T>(optionalAttribute: OptionalAttribute<T>) -> T? {
        guard let attribute = optionalAttribute.attribute else { return nil }
        return graph.contextValue(of: attribute, for: node)
    }
}

extension RuleContext: Equatable {
    /// Whether both contexts are for the same node of the same graph.
    public static func == (lhs: RuleContext<Value>, rhs: RuleContext<Value>) -> Bool {
        lhs.graph === rhs.graph && lhs.node == rhs.node
    }
}
