

/// A type-erased rule execution context (`AttributeGraph.AnyRuleContext`).
///
/// Allows dynamic, type-agnostic inspection and mutation of the evaluating attribute
/// and dependency reads during rule updates.
public struct AnyRuleContext: Equatable {
    private unowned(unsafe) let graph: Graph
    private let node: UInt32

    /// The attribute that owns this context (`AnyRuleContext.attribute`).
    public var attribute: AnyAttribute {
        get {
            AnyAttribute(id: AttributeID(index: node, generation: graph.table.generations[Int(node)]))
        }
        set {
            precondition(graph.contains(newValue.id), "AnyRuleContext: attribute is dead")
        }
    }

    /// Creates an untyped rule context for `attribute` (`AnyRuleContext.init(attribute:)`).
    public init(attribute: AnyAttribute) {
        guard let graph = GraphRegistry.graph(forTag: attribute.id.graphTag) else {
            preconditionFailure("AnyRuleContext created after graph was released")
        }
        self.graph = graph
        self.node = attribute.id.index
    }

    /// Creates an untyped rule context from a typed `RuleContext<Value>`.
    public init<Value>(_ context: RuleContext<Value>) {
        self.init(attribute: context.attribute.erased)
    }

    /// Reinterprets this context as a typed `RuleContext<Value>`.
    public func unsafeCast<Value>(to type: Value.Type = Value.self) -> RuleContext<Value> {
        let typedAttr = Attribute<Value>(id: attribute.id)
        return RuleContext<Value>(attribute: typedAttr)
    }

    /// Runs `body` within this rule context (`AnyRuleContext.update(body:)`).
    public func update(body: () -> Void) {
        graph.withUpdate(node: node, body)
    }

    /// Reads `attribute` as a dependency and reports whether it changed.
    public func changedValue<Value>(
        of attribute: Attribute<Value>,
        options: AGValueOptions = []
    ) -> (value: Value, changed: Bool) {
        graph.changedValue(of: attribute, for: node, options: options)
    }

    /// Reads `attribute` as a dependency and returns its value and change flags.
    public func valueAndFlags<Value>(
        of attribute: Attribute<Value>,
        options: AGValueOptions = []
    ) -> (value: Value, flags: AGChangedValueFlags) {
        graph.valueAndFlags(of: attribute, for: node, options: options)
    }

    /// Reads `attribute` as a dependency (`AnyRuleContext.subscript(Attribute)`).
    public subscript<Value>(attribute: Attribute<Value>) -> Value {
        graph.contextValue(of: attribute, for: node)
    }

    /// Reads `weakAttribute` if live as a dependency of this context's attribute (`AnyRuleContext.subscript(WeakAttribute)`,
    /// same native path as `RuleContext`). An empty or dead weak returns `nil` without touching the graph.
    public subscript<Value>(weakAttribute: WeakAttribute<Value>) -> Value? {
        guard let attribute = graph.attribute(of: weakAttribute) else { return nil }
        return graph.contextValue(of: attribute, for: node)
    }

    /// Reads `optionalAttribute` if present as a dependency of this context's attribute
    /// (`AnyRuleContext.subscript(OptionalAttribute)`); `nil` returns `nil` without touching the graph.
    public subscript<Value>(optionalAttribute: OptionalAttribute<Value>) -> Value? {
        guard let attribute = optionalAttribute.attribute else { return nil }
        return graph.contextValue(of: attribute, for: node)
    }

    /// Whether both contexts are for the same node of the same graph.
    public static func == (lhs: AnyRuleContext, rhs: AnyRuleContext) -> Bool {
        lhs.graph === rhs.graph && lhs.node == rhs.node
    }
}
