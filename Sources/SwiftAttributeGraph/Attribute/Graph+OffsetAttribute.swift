/// Marks the rules that stand for offset attributes, which native does not count as direct attributes.
protocol OffsetProjectionRule {
    var offsetSource: AttributeID { get }
}

private struct ProjectedRule<Source, Projected>: StatefulRule, OffsetProjectionRule {
    typealias Value = Projected
    static var initialValue: Projected? { nil }
    let source: Attribute<Source>
    let project: (Source) -> Projected
    let isEqual: (Projected, Projected) -> Bool
    var offsetSource: AttributeID { source.id }

    mutating func updateValue() {
        let next = project(source.value)
        if context.hasValue, isEqual(context.value, next) {
            return
        }
        context.value = next
    }
}

extension Graph {
    /// Projects a typed slice from `source` with an explicit equality comparator, cutting off downstream propagation
    /// when the projected value is unchanged.
    ///
    /// - Note: Unlike native `AGGraphCreateOffsetAttribute` + `AG::Graph::compare_edge_values`, `SwiftAttributeGraph`
    ///   does not expose raw `(offset, size)` byte slicing over arbitrary Swift generics because `BitwiseCopyable` does
    ///   not guarantee that padding bytes are initialized or that arbitrary byte ranges form valid `Bool`/`enum`
    ///   patterns. This API emulates the **change-cut decision** of a projected slice safely at the Swift type level;
    ///   for key-path projections, ``makeFocus(_:keyPath:)`` is also available.
    public func makeProjectedAttribute<Source, Projected>(
        of source: Attribute<Source>,
        project: @escaping (Source) -> Projected,
        isEqual: @escaping (Projected, Projected) -> Bool
    ) -> Attribute<Projected> {
        assertOwnThread()
        return makeStatefulRule(ProjectedRule(source: source, project: project, isEqual: isEqual))
    }

    /// Projects an `Equatable` slice from `source`, cutting off downstream propagation when the projected value is
    /// equal.
    public func makeProjectedAttribute<Source, Projected: Equatable>(
        of source: Attribute<Source>,
        project: @escaping (Source) -> Projected
    ) -> Attribute<Projected> {
        makeProjectedAttribute(of: source, project: project, isEqual: ==)
    }

    /// Creates an indirect attribute for Apple's size-less `AGGraphCreateOffsetAttribute`.
    ///
    /// - Note: Measured natively (`offset-tree` probe): without an explicit size, a change anywhere in the value reaches
    ///   the reader, also bytes before `offset`. So the default compares the whole value, `[0, MemoryLayout<Source>.size)`;
    ///   `offset` is only validated. An explicit size keeps its range (``makeOffsetIndirect(of:offset:size:)``).
    public func makeOffsetIndirect<Source: BitwiseCopyable>(
        of source: Attribute<Source>,
        offset: Int
    ) -> Attribute<Source> {
        let sourceSize = MemoryLayout<Source>.size
        precondition(offset >= 0 && offset <= sourceSize, "offset \(offset) exceeds source size \(sourceSize)")
        return makeOffsetIndirect(of: source, offset: 0, size: sourceSize)
    }

    /// Creates an indirect attribute with `(offset, size)` metadata for native-style edge-level range comparison.
    ///
    /// - Note: Returns `Attribute<Source>` (the full value), while downstream consumers are only dirtied when bytes
    ///   in `[offset, offset + size)` change (`size == 0` never marks changed; `offset == 0 && size == MemoryLayout<Source>.size`
    ///   always marks changed).
    public func makeOffsetIndirect<Source: BitwiseCopyable>(
        of source: Attribute<Source>,
        offset: Int,
        size: Int
    ) -> Attribute<Source> {
        assertOwnThread()
        let sourceSize = MemoryLayout<Source>.size
        precondition(offset >= 0 && offset < 0x3fff_ffff, "invalid offset: \(offset)")
        precondition(size >= 0, "invalid negative size: \(size)")
        let (end, overflow) = offset.addingReportingOverflow(size)
        precondition(!overflow && end <= sourceSize, "offset range [\(offset), +\(size)) exceeds \(sourceSize)")
        let indirect = makeIndirect(source)
        offsetIndirects[indirect.id.index] = (accumulatedOffset(of: source.id) + offset, size)
        return indirect
    }

    /// Creates a typed `Attribute<Field>` projecting `keyPath` from `source` as a true indirect attribute (no
    /// intermediate rule), so consumers only read `Field` while the edge to it uses `(offset, size)` range comparison
    /// and sticky `changed` semantics.
    public func makeOffsetFieldAttribute<Source: BitwiseCopyable, Field: BitwiseCopyable>(
        of source: Attribute<Source>,
        keyPath: KeyPath<Source, Field>
    ) -> Attribute<Field> {
        assertOwnThread()
        guard let offset = MemoryLayout<Source>.offset(of: keyPath) else {
            preconditionFailure("makeOffsetFieldAttribute: keyPath must refer to a stored property")
        }
        precondition(table.isLive(source.id), "makeOffsetFieldAttribute: the source attribute is dead")
        let totalOffset = accumulatedOffset(of: source.id) + offset
        return allocateOffsetIndirect(
            source: source.id,
            totalOffset: totalOffset,
            size: MemoryLayout<Field>.size,
            reader: { [unowned self] in
                let prev = self.evaluatingNode
                self.evaluatingNode = Graph.noNode
                defer { self.evaluatingNode = prev }
                return self.read(source)[keyPath: keyPath]
            }
        )
    }

    /// Creates a typed offset indirect attribute (`Attribute.unsafeOffset(at:as:)` → `_AGGraphCreateOffsetAttribute2`
    /// `0x1b1a6d158` → `create_offset_attribute` `0x1b1a6d07c` → `AG::Graph::add_indirect_attribute` `0x1b1a55858`).
    ///
    /// Reuses the same `IndirectNode` + `offsetIndirects` + `offsetFieldReaders` mechanism as
    /// ``makeOffsetFieldAttribute(of:keyPath:)``, matching native offset validation at creation, zero-offset
    /// same-size short-circuit on existing indirect/offset attributes, range comparison, sticky change propagation,
    /// and counter transparency.
    func makeTypedOffsetAttribute<Source, Member>(
        of source: Attribute<Source>,
        at offset: Int,
        as _: Member.Type
    ) -> Attribute<Member> {
        assertOwnThread()
        precondition(offset >= 0 && offset < 0x3fff_ffff, "invalid offset: \(source.id.rawValue), \(offset)")
        precondition(table.isLive(source.id), "unsafeOffset(at:as:): the source attribute is dead")
        let memberSize = MemoryLayout<Member>.size

        // Native `create_offset_attribute` (`0x1b1a6d0c4–0x1b1a6d100`): offset == 0 on an existing indirect/offset
        // whose declared size matches `memberSize` returns the attribute itself without requiring `Subgraph.current`.
        if offset == 0,
           table.state[Int(source.id.index)] & NodeState.indirect != 0,
           rangeOf(source.id.index)?.size == memberSize {
            return Attribute<Member>(id: source.id)
        }

        // Native `create_offset_attribute` reads the current subgraph of the thread after the shortcut and stops when there is none
        // (`.cold.1`; `kpNoSubgraph`, `uoNoSubgraph`). A rule body has none of its own: it keeps whatever was current where the read came from
        // (`semCurrentInRule`, `semInRule`).
        let current = ThreadLocalSubgraph.get()
        precondition(current != 0 && current != ThreadLocalSubgraph.cleared, "attempting to create attribute with no subgraph")

        let baseOffset = accumulatedOffset(of: source.id)
        let (totalOffset, offsetOverflow) = baseOffset.addingReportingOverflow(offset)
        precondition(!offsetOverflow && totalOffset < 0x3fff_ffff,
                     "indirect attribute overflowed: \(baseOffset) + \(offset)")

        // Validate the accumulated absolute range against the terminal container, not the declared size of an
        // intermediate mutable indirect. Native `add_indirect_attribute` resolves the source chain before checking
        // `totalOffset + size` (`0x1b1a55858`); e.g. an 8-byte indirect over bytes 8...16 of a 16-byte Pair can
        // still expose a 4-byte field at relative offset zero (absolute range 8...12).
        let containerSize = resolveTerminalLiveNode(source.id).map { table.box(at: $0).valueByteSize }
            ?? MemoryLayout<Source>.size
        let (end, endOverflow) = totalOffset.addingReportingOverflow(memberSize)
        precondition(!endOverflow && end <= containerSize,
                     "invalid size for indirect attribute: \(end) vs \(containerSize)")

        let made: Attribute<Member> = allocateOffsetIndirect(
            source: source.id,
            totalOffset: totalOffset,
            size: memberSize,
            reader: { [unowned self] in
                let prev = self.evaluatingNode
                self.evaluatingNode = Graph.noNode
                defer { self.evaluatingNode = prev }
                let sourceValue = self.read(source)
                return withUnsafePointer(to: sourceValue) { ptr in
                    UnsafeRawPointer(ptr).advanced(by: offset).assumingMemoryBound(to: Member.self).pointee
                }
            }
        )
        registerMemberComparison(of: made, at: totalOffset, as: Member.self)
        return made
    }

    /// For an offset whose terminal source has a policy of the engine's own (``ValuePolicy/viewValue`` and the rest, which have no native
    /// mode), registers the comparison its reader edges use: the `Member` at `offset` in the old and new value of the source, compared with
    /// that same policy. Native has no such policy, so nothing to match; it keeps what a `Focus` rule of the member under the policy did,
    /// where the layout path would compare bytes (``NodeType/rangeEqual(_:_:offset:size:)``). A source with a native mode uses the layout.
    func registerMemberComparison<Member>(of offsetAttribute: Attribute<Member>, at offset: Int, as _: Member.Type) {
        guard let terminal = resolveTerminalLiveNode(offsetAttribute.id), let policy = table.box(at: terminal).valuePolicy else { return }
        if case .comparison = policy { return }
        let type = comparators.nodeType(policy, for: Member.self)
        offsetMemberComparators[offsetAttribute.id.index] = { old, new in
            func member<S>(_ value: S) -> Member {
                withUnsafePointer(to: value) { UnsafeRawPointer($0).advanced(by: offset).assumingMemoryBound(to: Member.self).pointee }
            }
            return type.isEqual(_openExistential(old, do: member), _openExistential(new, do: member))
        }
    }

    private func allocateOffsetIndirect<Member>(
        source: AttributeID,
        totalOffset: Int,
        size: Int,
        reader: @escaping () -> Any
    ) -> Attribute<Member> {
        let s = Int(source.index)
        let initialState: UInt16 = NodeState.hasValue | NodeState.indirect
        let seenVersion = table.state[s] & NodeState.hasValue != 0 ? table.versions[s] : 0
        let id = allocate(IndirectNode<Member>(source: source, sourceSeenVersion: seenVersion), state: initialState)
        offsetIndirects[id.index] = (totalOffset, size)
        offsetFieldReaders[id.index] = reader
        rebuildIndirectEdges(for: id.index)
        return Attribute<Member>(id: id)
    }
}
