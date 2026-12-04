import Foundation

/// The size, alignment and extra inhabitants Swift gives a type when it is compiled against native AttributeGraph.
///
/// The attribute types are smaller natively: `AnyAttribute`, `Attribute`, `IndirectAttribute`, `OptionalAttribute`,
/// `AnyOptionalAttribute`, `RuleContext` and `AnyRuleContext` wrap an `AnyAttribute`, a `UInt32` (4 bytes, aligned to 4, no extra
/// inhabitants), and `WeakAttribute` and `AnyWeakAttribute` an attribute and a seed (8 bytes, aligned to 4). Here they are 8 bytes or more,
/// aligned to 8, so a type that holds one has another layout. Native places bodies and values in the pages of a subgraph with its own layout
/// (`Graph.pageOfNewNode`), so the engine lays the type out again as Swift would with the native leaves.
///
/// Measured on macOS 15.8.3, Debug and Release equal (`layouts` in
/// `tools/GraphContinuationProbe/Results/CachedResiduals-2026-12-03/min`):
/// - a struct or a tuple places its fields in order, each at its alignment; the size is not rounded up to the alignment; the extra
///   inhabitants are those of the field with most;
/// - an enum with one payload case uses the extra inhabitants of the payload for its empty cases when there are enough (it keeps the rest);
///   otherwise it adds tag bytes and has none (`Attribute<Int>??` is 6 bytes);
/// - an enum with several payload cases is the largest payload and tag bytes; the unused tag values are its extra inhabitants
///   (`LMultiSmall?` is 5 bytes).
///
/// A type that holds no attribute type keeps the layout of the engine, read from its value witnesses. Limit [?]: a non-generic enum
/// with several payload cases that holds an attribute and whose payloads share spare bits (a class reference beside an attribute, say) is
/// laid out by the compiler in those bits, with no tag byte; the runtime, like this function, does not use them.
enum NativeLayout {
    struct Shape: Equatable {
        var size: Int
        var alignment: Int
        var extraInhabitants: Int
        /// Whether the type holds an attribute type, so its native layout may not be the engine's.
        var differs: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var shapes: [ObjectIdentifier: Shape] = [:]

    /// The nominal type descriptors of the attribute types, with their native shape.
    private static let leaves: [Int: Shape] = {
        let small = Shape(size: 4, alignment: 4, extraInhabitants: 0, differs: true)
        let weak = Shape(size: 8, alignment: 4, extraInhabitants: 0, differs: true)
        var leaves: [Int: Shape] = [:]
        for type in [Attribute<Int>.self, AnyAttribute.self, IndirectAttribute<Int>.self, OptionalAttribute<Int>.self,
                     AnyOptionalAttribute.self, RuleContext<Int>.self, AnyRuleContext.self] as [Any.Type] {
            leaves[descriptor(of: type)] = small
        }
        for type in [WeakAttribute<Int>.self, AnyWeakAttribute.self] as [Any.Type] {
            leaves[descriptor(of: type)] = weak
        }
        return leaves
    }()

    /// The native shape of `type`, computed once per process.
    static func shape(of type: Any.Type) -> Shape {
        let key = ObjectIdentifier(type)
        lock.lock()
        let known = shapes[key]
        lock.unlock()
        if let known { return known }
        var computed: [ObjectIdentifier: Shape] = [:]
        let shape = compute(type, into: &computed)
        lock.lock()
        shapes.merge(computed) { old, _ in old }
        lock.unlock()
        return shape
    }

    /// What a type is made of, as far as its layout goes.
    private struct Parts {
        enum Kind { case record, enumeration }
        var kind: Kind
        var types: [Any.Type]
        /// For an enum: whether each payload case is `indirect`.
        var indirect: [Bool] = []
        var emptyCases = 0
    }

    /// Computes the shape of `type` and of every type inside it, in post-order with an explicit stack: a type can nest deeply (a generic
    /// wrapped many times), and no traversal of the engine relies on the call stack.
    private static func compute(_ root: Any.Type, into memo: inout [ObjectIdentifier: Shape]) -> Shape {
        var stack: [(type: Any.Type, parts: Parts?)] = [(root, nil)]
        while let (type, expanded) = stack.popLast() {
            let key = ObjectIdentifier(type)
            if let parts = expanded {
                memo[key] = combine(type, parts) { memo[ObjectIdentifier($0)] ?? cached($0)! }
                continue
            }
            if memo[key] != nil { continue }
            if let known = cached(type) {
                memo[key] = known
                continue
            }
            if let leaf = leaves[descriptor(of: type)] {
                memo[key] = leaf
                continue
            }
            guard let parts = parts(of: type) else {
                memo[key] = engineShape(of: type)
                continue
            }
            stack.append((type, parts))
            for child in parts.types where memo[ObjectIdentifier(child)] == nil {
                stack.append((child, nil))
            }
        }
        return memo[ObjectIdentifier(root)]!
    }

    private static func cached(_ type: Any.Type) -> Shape? {
        lock.lock()
        defer { lock.unlock() }
        return shapes[ObjectIdentifier(type)]
    }

    private static func combine(_ type: Any.Type, _ parts: Parts, shapeOf: (Any.Type) -> Shape) -> Shape {
        var children = parts.types.map(shapeOf)
        for (index, isIndirect) in parts.indirect.enumerated() where isIndirect {
            children[index] = Shape(size: 8, alignment: 8, extraInhabitants: 0, differs: false)  // a box: never differs
        }
        guard children.contains(where: \.differs) else { return engineShape(of: type) }
        switch parts.kind {
        case .record:
            var size = 0, alignment = 1, extraInhabitants = 0
            for child in children {
                let mask = child.alignment - 1
                size = (size + mask) & ~mask
                size += child.size
                alignment = max(alignment, child.alignment)
                extraInhabitants = max(extraInhabitants, child.extraInhabitants)
            }
            return Shape(size: size, alignment: alignment, extraInhabitants: extraInhabitants, differs: true)
        case .enumeration:
            let alignment = children.map(\.alignment).max() ?? 1
            if children.count == 1 {
                let payload = children[0]
                if payload.extraInhabitants >= parts.emptyCases {
                    return Shape(size: payload.size, alignment: alignment,
                                 extraInhabitants: payload.extraInhabitants - parts.emptyCases, differs: true)
                }
                let tags = tagCount(payloadSize: payload.size, emptyCases: parts.emptyCases - payload.extraInhabitants, payloadCases: 1)
                return Shape(size: payload.size + tagBytes(tags), alignment: alignment, extraInhabitants: 0, differs: true)
            }
            let size = children.map(\.size).max() ?? 0
            let tags = tagCount(payloadSize: size, emptyCases: parts.emptyCases, payloadCases: children.count)
            let bytes = tagBytes(tags)
            let values = bytes >= 4 ? Int(UInt32.max) + 1 : 1 << (8 * bytes)
            return Shape(size: size + bytes, alignment: alignment, extraInhabitants: min(values - tags, 0x7FFF_FFFF), differs: true)
        }
    }

    /// The tag values an enum needs: one per payload case, and those that number its empty cases in the payload (`getEnumTagCounts` of the
    /// runtime).
    private static func tagCount(payloadSize: Int, emptyCases: Int, payloadCases: Int) -> Int {
        guard emptyCases > 0 else { return payloadCases }
        if payloadSize >= 4 { return payloadCases + 1 }
        let bits = 8 * payloadSize
        let casesPerTag = 1 << bits
        return payloadCases + (emptyCases + casesPerTag - 1) / casesPerTag
    }

    private static func tagBytes(_ tags: Int) -> Int {
        tags <= 1 ? 0 : tags < 256 ? 1 : tags < 65536 ? 2 : 4
    }

    private static func parts(of type: Any.Type) -> Parts? {
        switch MetadataKind(of: type) {
        case .structure:
            guard hasFieldDescriptor(type) else { return nil }
            return Parts(kind: .record, types: fieldTypes(of: type))
        case .tuple:
            return Parts(kind: .record, types: fieldTypes(of: type))
        case .enumeration, .optional:
            var types: [Any.Type] = []
            var indirect: [Bool] = []
            let resolved = forEachEnumPayloadRecord(of: type) { _, _, payload, isIndirect in
                // An indirect payload is a box the enum points to, and it may hold the enum itself: it is not looked into.
                types.append(isIndirect ? UnsafeRawPointer.self : payload)
                indirect.append(isIndirect)
                return true
            }
            guard resolved else { return nil }
            let descriptor = unsafeBitCast(type, to: UnsafeRawPointer.self).advanced(by: 8).assumingMemoryBound(to: UnsafeRawPointer.self).pointee
            let emptyCases = Int(descriptor.advanced(by: 24).assumingMemoryBound(to: UInt32.self).pointee)
            return Parts(kind: .enumeration, types: types, indirect: indirect, emptyCases: emptyCases)
        case .class, .other:
            return nil
        }
    }

    /// The types of the stored fields of a struct or the elements of a tuple, in order.
    private static func fieldTypes(of type: Any.Type) -> [Any.Type] {
        (0..<recursiveChildCount(type)).map { index in
            var metadata = FieldReflectionMetadata()
            let field = recursiveChildMetadata(type, index: index, fieldMetadata: &metadata)
            if let name = metadata.name, let free = metadata.freeName { free(name) }
            return field
        }
    }

    private static func isNominal(_ type: Any.Type) -> Bool {
        let kind = MetadataKind(of: type)
        return kind == .structure || kind == .enumeration
    }

    /// The nominal type descriptor of a struct or an enum (the word after the kind), or 0 for another kind of type.
    private static func descriptor(of type: Any.Type) -> Int {
        guard isNominal(type) else { return 0 }
        return unsafeBitCast(type, to: UnsafePointer<Int>.self)[1]
    }

    private static func hasFieldDescriptor(_ type: Any.Type) -> Bool {
        let descriptor = unsafeBitCast(type, to: UnsafeRawPointer.self).advanced(by: 8).assumingMemoryBound(to: UnsafeRawPointer.self).pointee
        return descriptor.advanced(by: 16).assumingMemoryBound(to: Int32.self).pointee != 0
    }

    /// The layout the engine gives `type`, from its value witnesses.
    private static func engineShape(of type: Any.Type) -> Shape {
        let witnesses = unsafeBitCast(type, to: UnsafePointer<UnsafePointer<LayoutWitnesses>>.self)[-1].pointee
        return Shape(size: witnesses.size, alignment: Int(witnesses.flags & 0xFF) + 1,
                     extraInhabitants: Int(witnesses.extraInhabitantCount), differs: false)
    }

    /// The value witness table up to the count of extra inhabitants.
    private struct LayoutWitnesses {
        var p0, p1, p2, p3, p4, p5, p6, p7: UnsafeRawPointer
        var size: Int
        var stride: Int
        var flags: UInt32
        var extraInhabitantCount: UInt32
    }
}

/// The layouts one graph asks for, by type: `nativeBodyLayout(of:)` takes a lock and a dictionary lookup, and every node made asks for the
/// layout of its body or of its value. A small direct-mapped table, used from the graph's thread only, answers the types it has seen.
struct NativeLayoutCache {
    private struct Entry {
        var type: UnsafeRawPointer?
        var size: Int32
        var alignment: Int32
    }

    private static let slots = 64
    private var entries = [Entry](repeating: Entry(type: nil, size: 0, alignment: 1), count: NativeLayoutCache.slots)

    @inline(__always) mutating func layout(of type: Any.Type) -> (size: Int, alignment: Int) {
        let key = unsafeBitCast(type, to: UnsafeRawPointer.self)
        let bits = UInt(bitPattern: key)
        let slot = Int((bits >> 3) ^ (bits >> 9)) & (Self.slots - 1)
        let entry = entries[slot]
        if entry.type == key { return (Int(entry.size), Int(entry.alignment)) }
        let layout = nativeBodyLayout(of: type)
        entries[slot] = Entry(type: key, size: Int32(layout.size), alignment: Int32(layout.alignment))
        return layout
    }
}
