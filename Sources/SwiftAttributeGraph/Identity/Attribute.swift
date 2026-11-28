/// A typed handle to an attribute. It carries only the ID, so it is cheap to copy and does not retain the graph.
@dynamicMemberLookup
@propertyWrapper
public struct Attribute<Value>: Hashable, Sendable {
    /// Two handles are equal when they name the same slot of the same graph, as in native AttributeGraph, whose identifier is an offset with no
    /// generation: the handle of a freed attribute equals the one that takes its slot next.
    @inlinable public static func == (lhs: Attribute<Value>, rhs: Attribute<Value>) -> Bool { lhs.id.sameSlot(as: rhs.id) }
    @inlinable public func hash(into hasher: inout Hasher) { id.hashSlot(into: &hasher) }

    /// The ID of the attribute inside its graph.
    public let id: AttributeID

    /// Creates a handle from an ID. The caller is responsible for the type matching the stored value.
    @inlinable public init(id: AttributeID) { self.id = id }

    /// Creates a handle copying `attribute`.
    @inlinable public init(_ attribute: Attribute<Value>) { self = attribute }

    /// The value of the attribute read from the graph whose rule is running on this thread (for `@Attribute` property
    /// wrapper usage inside a ``Rule`` or ``StatefulRule``).
    @inlinable public var wrappedValue: Value { value }

    /// The attribute handle itself (`$property` when used as `@Attribute`).
    @inlinable public var projectedValue: Attribute<Value> {
        get { self }
        set { self = newValue }
    }

    /// Projects a field of `Value` into a ``Focus`` child attribute in the graph whose rule is running on this thread.
    public subscript<Member>(dynamicMember keyPath: KeyPath<Value, Member>) -> Attribute<Member> {
        self[keyPath: keyPath]
    }

    /// Projects a field of `Value` into a ``Focus`` child attribute in the graph whose rule is running on this thread,
    /// or in the owning graph if called outside a running rule.
    public subscript<Member>(keyPath keyPath: KeyPath<Value, Member>) -> Attribute<Member> {
        if let graph = ThreadLocalGraph.current() {
            return graph.makeFocus(self, keyPath: keyPath)
        }
        guard let graph = GraphRegistry.graph(forTag: id.graphTag) else {
            preconditionFailure("Attribute[keyPath:] requires either a running rule or a registered owning Graph")
        }
        return graph.makeFocus(self, keyPath: keyPath)
    }

    /// The handle without its value type.
    @inlinable public var erased: AnyAttribute { AnyAttribute(id: id) }
}

/// A handle to an attribute whose value type is not known at the use site.
public struct AnyAttribute: Hashable, Sendable {
    /// The same rule as for ``Attribute``: the slot and the graph, not the generation.
    @inlinable public static func == (lhs: AnyAttribute, rhs: AnyAttribute) -> Bool { lhs.id.sameSlot(as: rhs.id) }
    @inlinable public func hash(into hasher: inout Hasher) { id.hashSlot(into: &hasher) }

    /// The flags of an attribute, as native names them (`AnyAttribute.Flags`).
    public typealias Flags = AttributeFlags

    /// The ID of the attribute inside its graph.
    public let id: AttributeID

    /// Creates a handle from an ID.
    @inlinable public init(id: AttributeID) { self.id = id }
}

extension Attribute {
    /// The same attribute seen as holding a `V`; nothing is converted (`Attribute.unsafeCast(to:)` in native
    /// AttributeGraph). The caller is responsible for the type matching the stored value.
    @inlinable
    public func unsafeCast<V>(to _: V.Type) -> Attribute<V> {
        Attribute<V>(id: id)
    }
}

extension AnyAttribute {
    /// The same attribute seen as holding a `Value`; nothing is converted (`AnyAttribute.unsafeCast(to:)` in native
    /// AttributeGraph). The caller is responsible for the type matching the stored value.
    @inlinable
    public func unsafeCast<Value>(to _: Value.Type) -> Attribute<Value> {
        if erasedOffsetsMade != 0, let made = castOfErasedOffset(to: Value.self) { return Attribute<Value>(id: made) }
        return Attribute<Value>(id: id)
    }
}
