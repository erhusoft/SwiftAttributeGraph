import Foundation

/// The comparison layout native AttributeGraph builds for a type in a comparison mode, and the comparison it runs with it
/// (`LayoutDescriptor` on heap mode 0: `make_layout`, `visit_element`, `visit_case`, `visit_existential`, `compare_indirect`,
/// `compare_existential_values`; decompiled and checked against the 15.8.3 disassembly).
///
/// A layout is built once per (type, mode) in the process, as native keeps it in `TypeDescriptorCache`:
/// - a type of size 0 has none;
/// - a type that is `Equatable` is compared with its `==` when the mode reaches its threshold, 3 for a POD and 2 otherwise
///   (`should_visit_fields`);
/// - otherwise by its kind. A struct or a tuple compares each field as its type at the top, building the field's layout at once (a
///   synchronous nested fetch, which warms the field's own entry), and a field with no layout, or a `weak` or `unowned` one, by its
///   bytes. An enum compares the tag, then the payload as a field; an `indirect` payload is the box pointer in mode 0, and otherwise a
///   comparison of what the boxes hold, with the payload's layout asked for at comparison time. An existential is its bytes in mode 0,
///   and in mode 1 when it is class-bound; otherwise its dynamic types are compared and then the values, with the dynamic type's
///   layout asked for at comparison time. A class has no layout; a function, a metatype and anything else is its bytes;
/// - a layout of bytes only is the bytes of the value (native's descriptor `1`).
///
/// A layout asked for at comparison time (an indirect payload, a dynamic type) is fetched with the comparison's options: without
/// `fetchLayoutsSynchronously` its first request in the process is cold and the values are compared by their bytes.
///
/// Measured on macOS 15.8.3 in `tools/GraphContinuationProbe/Results/FieldLayout-2026-12-03` (`FieldLayoutComparisonTests`). Not
/// modeled: the type descriptor overrides (`AGOverrideComparisonForTypeDescriptor`), the second table of `==` overrides, retroactive
/// conformances, the limit of nested enums (native stops after 7), the context of a function (compared as bytes: equal captures
/// measured unequal) and `any Error` (its bytes; not measured).
///
/// Building walks the types with an explicit stack and comparing walks the values with one: an indirect enum can nest without bound.
enum ComparisonLayout {
    /// How the values of one type are compared.
    enum Layout {
        /// The bytes of the value, `count` of them.
        case bytes(Int)
        /// A program of items.
        case program(Program)
    }

    /// The items of a layout, in the order of the fields.
    final class Program {
        enum Item {
            case bytes(offset: Int, count: Int)
            /// `count` is the size of the field, for a comparison of a part of the value (``equalPartially(_:_:_:offset:size:mode:)``).
            case equals(offset: Int, count: Int, compare: (UnsafeRawPointer, UnsafeRawPointer) -> Bool)
            case enumeration(offset: Int, EnumLayout)
            case existential(offset: Int, count: Int, ExistentialLayout)

            /// The bytes the item covers.
            var extent: (offset: Int, count: Int) {
                switch self {
                case let .bytes(offset, count), let .equals(offset, count, _), let .existential(offset, count, _): return (offset, count)
                case let .enumeration(offset, layout): return (offset, layout.size)
                }
            }
        }

        let items: [Item]
        /// Whether no item needs the walker: no enum and no existential.
        let isFlat: Bool

        init(items: [Item]) {
            self.items = items
            isFlat = items.allSatisfy {
                switch $0 {
                case .bytes, .equals: return true
                case .enumeration, .existential: return false
                }
            }
        }
    }

    /// An enum: its tag, then the payload of the case.
    final class EnumLayout {
        enum Case {
            case empty
            /// The payload is in the value; compared with this layout.
            case inline(Layout)
            /// The payload is in a box whose pointer is in the value.
            case indirect(payload: Any.Type)
        }

        let metadata: UnsafeRawPointer
        let size: Int
        let alignment: Int
        /// By tag: payload cases first, as the runtime numbers them.
        let cases: [Case]

        init(type: Any.Type, cases: [Case]) {
            metadata = unsafeBitCast(type, to: UnsafeRawPointer.self)
            let witnesses = Witnesses.of(type)
            size = witnesses.size
            alignment = witnesses.alignment
            self.cases = cases
        }

        func tag(_ value: UnsafeRawPointer) -> Int {
            Int(Witnesses.enumTable(metadata).getEnumTag(value, metadata))
        }

        func project(_ value: UnsafeMutableRawPointer) {
            Witnesses.enumTable(metadata).destructiveProjectEnumData(value, metadata)
        }
    }

    /// An existential container, opaque (`Any`, `any P`) or class-bound (`AnyObject`, `any P & AnyObject`).
    final class ExistentialLayout {
        let isClassBound: Bool

        init(isClassBound: Bool) { self.isClassBound = isClassBound }

        /// The dynamic type and the address of the value of the container at `container`.
        func project(_ container: UnsafeRawPointer) -> (type: UnsafeRawPointer, value: UnsafeRawPointer) {
            if isClassBound {
                let object = container.load(as: UnsafeRawPointer.self)
                let type: Any.Type = Swift.type(of: Unmanaged<AnyObject>.fromOpaque(object).takeUnretainedValue())
                return (unsafeBitCast(type, to: UnsafeRawPointer.self), container)
            }
            let type = container.load(fromByteOffset: 3 * MemoryLayout<UnsafeRawPointer>.size, as: UnsafeRawPointer.self)
            let flags = Witnesses.flags(type)
            guard flags & Witnesses.isNonInline != 0 else { return (type, container) }
            let box = container.load(as: UnsafeRawPointer.self)
            let alignMask = Int(flags & 0xFF)
            return (type, box + ((Witnesses.heapHeaderSize + alignMask) & ~alignMask))
        }
    }

    /// What a request of a layout found.
    enum Fetched {
        /// The entry was not ready: the values are compared by their bytes.
        case cold
        /// The layout, or `nil` when the type has none (compared by its bytes).
        case ready(Layout?)
    }

    // MARK: - Fetching

    /// Asks the layout cache for the entry (`type`, `lowByte`) and returns the layout if it was ready. A cold request builds the layout
    /// too, as native's background queue would right after the miss, so its fields' entries are warm afterwards.
    static func fetch(_ type: Any.Type, lowByte: UInt8, synchronously: Bool) -> Fetched {
        let ready = ComparisonLayoutCache.shared.fetch(type, lowByte: lowByte, synchronously: synchronously)
        // With the background queue the layout is built there; a cold request builds nothing on this thread.
        if !ready && ComparisonLayoutCache.buildsLayoutsInBackground { return .cold }
        let built = layout(of: type, mode: lowByte)
        return ready ? .ready(built) : .cold
    }

    /// The layout of `type` in `mode`, built once per process.
    static func layout(of type: Any.Type, mode: UInt8) -> Layout? {
        let key = Key(type: ObjectIdentifier(type), mode: mode)
        lock.lock()
        let known = layouts[key]
        lock.unlock()
        if let known { return known.layout }
        var built: [Key: Entry] = [:]
        let layout = build(type, mode: mode, into: &built)
        lock.lock()
        layouts.merge(built) { old, _ in old }
        let entry = layouts[key]!
        lock.unlock()
        return entry.layout
    }

    // MARK: - Comparing

    /// Whether the values at `left` and `right` are equal under `layout`; `nil` compares `count` bytes. Layouts asked for on the way are
    /// fetched in `mode`, at once when `synchronously`.
    static func equal(_ layout: Layout?, count: Int, _ left: UnsafeRawPointer, _ right: UnsafeRawPointer,
                      mode: UInt8, synchronously: Bool) -> Bool {
        switch layout {
        case nil:
            return bytesEqual(left, right, count)
        case let .bytes(count)?:
            return bytesEqual(left, right, count)
        case let .program(program)?:
            if program.isFlat { return flatEqual(program, left, right) }
            return walk(program, left, right, mode: mode, synchronously: synchronously)
        }
    }

    /// Whether the bytes `[offset, offset + size)` of the values at `left` and `right` are equal under `layout`, as native
    /// `LayoutDescriptor::compare_partial` (15.7.9 C `0x18a880e58`) compares the range of an offset edge (`compare_edge_values`,
    /// `0x18a8857a4`):
    /// - with no layout, the bytes of the range;
    /// - an item inside the range is compared as in ``equal(_:count:_:_:mode:synchronously:)``;
    /// - an item the range cuts is compared by its bytes inside the range: at the start `find_partial` (`0x18a88665c`) skips the items
    ///   before the range and compares the rest of the one it lands in as bytes; at the end `Compare::operator()` (`0x18a879c70`)
    ///   compares the part of an `==` item inside the range as bytes.
    ///
    /// Native nests the layout of some fields (items 7 and 8) and compares a nested layout the range leaves by its bytes; the engine's
    /// layouts are flat, so a range that starts inside such a field and ends after it compares its items one by one. Not measured.
    static func equalPartially(_ layout: Layout?, _ left: UnsafeRawPointer, _ right: UnsafeRawPointer, offset: Int, size: Int,
                               mode: UInt8) -> Bool {
        guard case let .program(program)? = layout else { return bytesEqual(left + offset, right + offset, size) }
        let end = offset + size
        var items: [Program.Item] = []
        for item in program.items {
            let extent = item.extent
            let itemEnd = extent.offset + extent.count
            if itemEnd <= offset || extent.offset >= end { continue }
            if extent.offset >= offset && itemEnd <= end {
                items.append(item)
            } else {
                let from = max(extent.offset, offset)
                items.append(.bytes(offset: from, count: min(itemEnd, end) - from))
            }
        }
        let part = Program(items: items)
        if part.isFlat { return flatEqual(part, left, right) }
        return walk(part, left, right, mode: mode, synchronously: false)
    }

    /// A comparator for values of `Value` in `mode` that builds its layout on its first comparison. Layouts asked for at comparison
    /// time are fetched without waiting, as a native attribute does (`0x80000100 | mode`).
    static func comparator<Value>(for _: Value.Type, mode: UInt8) -> (Value, Value) -> Bool {
        let size = MemoryLayout<Value>.size
        if size == 0 { return { _, _ in true } }
        let resolved = Resolved(Value.self, mode: mode)
        return { left, right in
            let layout = resolved.layout
            return withUnsafePointer(to: left) { l in
                withUnsafePointer(to: right) { r in
                    equal(layout, count: size, UnsafeRawPointer(l), UnsafeRawPointer(r), mode: mode, synchronously: false)
                }
            }
        }
    }

    /// The layout of one type and mode, built when first read.
    private final class Resolved {
        let type: Any.Type
        let mode: UInt8
        private var built = false
        private var cached: Layout?

        init(_ type: Any.Type, mode: UInt8) {
            self.type = type
            self.mode = mode
        }

        var layout: Layout? {
            if !built {
                cached = ComparisonLayout.layout(of: type, mode: mode)
                built = true
            }
            return cached
        }
    }

    private static func flatEqual(_ program: Program, _ left: UnsafeRawPointer, _ right: UnsafeRawPointer) -> Bool {
        for item in program.items {
            switch item {
            case let .bytes(offset, count):
                if !bytesEqual(left + offset, right + offset, count) { return false }
            case let .equals(offset, _, compare):
                if !compare(left + offset, right + offset) { return false }
            case .enumeration, .existential:
                preconditionFailure("not a flat program")
            }
        }
        return true
    }

    /// One program being compared: its next item, the two values, and the copies it owns (an enum's payloads, projected).
    private struct Frame {
        let program: Program
        var next = 0
        let left: UnsafeRawPointer
        let right: UnsafeRawPointer
        let scratch: UnsafeMutableRawPointer?
    }

    /// Compares with an explicit stack: an enum's payload or an existential's value is a frame of its own, compared before the next
    /// item of the frame below, so the items run in native's order and the first difference stops the comparison.
    private static func walk(_ program: Program, _ left: UnsafeRawPointer, _ right: UnsafeRawPointer,
                             mode: UInt8, synchronously: Bool) -> Bool {
        var frames = [Frame(program: program, left: left, right: right, scratch: nil)]
        defer { for frame in frames { frame.scratch?.deallocate() } }

        /// Compares `count` bytes or pushes a frame; `false` when bytes differ. Takes `scratch` over.
        func enter(_ layout: Layout?, count: Int, _ l: UnsafeRawPointer, _ r: UnsafeRawPointer,
                   scratch: UnsafeMutableRawPointer?) -> Bool {
            switch layout {
            case let .program(program)?:
                frames.append(Frame(program: program, left: l, right: r, scratch: scratch))
                return true
            case let .bytes(count)?:
                defer { scratch?.deallocate() }
                return bytesEqual(l, r, count)
            case nil:
                defer { scratch?.deallocate() }
                return bytesEqual(l, r, count)
            }
        }

        while let top = frames.last {
            if top.next == top.program.items.count {
                frames.removeLast().scratch?.deallocate()
                continue
            }
            frames[frames.count - 1].next += 1
            switch top.program.items[top.next] {
            case let .bytes(offset, count):
                if !bytesEqual(top.left + offset, top.right + offset, count) { return false }
            case let .equals(offset, _, compare):
                if !compare(top.left + offset, top.right + offset) { return false }
            case let .enumeration(offset, layout):
                let l = top.left + offset, r = top.right + offset
                let tag = layout.tag(l)
                if tag != layout.tag(r) { return false }
                guard tag < layout.cases.count else { continue }
                switch layout.cases[tag] {
                case .empty:
                    continue
                case let .inline(payload):
                    // Native projects copies of the values (`destructiveProjectEnumData` changes them); a copy of the bytes is
                    // enough, and it is never destroyed, so it takes no reference of its own.
                    let stride = (layout.size + layout.alignment - 1) & ~(layout.alignment - 1)
                    let scratch = UnsafeMutableRawPointer.allocate(byteCount: max(2 * stride, 1), alignment: layout.alignment)
                    scratch.copyMemory(from: l, byteCount: layout.size)
                    (scratch + stride).copyMemory(from: r, byteCount: layout.size)
                    layout.project(scratch)
                    layout.project(scratch + stride)
                    if !enter(payload, count: layout.size, UnsafeRawPointer(scratch), UnsafeRawPointer(scratch + stride),
                              scratch: scratch) { return false }
                case let .indirect(payloadType):
                    let boxes = projectedBoxes(layout, l, r)
                    if boxes.left == boxes.right { continue }
                    let flags = Witnesses.flags(unsafeBitCast(payloadType, to: UnsafeRawPointer.self))
                    let alignMask = Int(flags & 0xFF)
                    let offset = (Witnesses.heapHeaderSize + alignMask) & ~alignMask
                    let count = Witnesses.of(payloadType).size
                    let fetched = fetch(payloadType, lowByte: mode, synchronously: synchronously)
                    guard case let .ready(payload) = fetched else {
                        if !bytesEqual(boxes.left + offset, boxes.right + offset, count) { return false }
                        continue
                    }
                    if !enter(payload, count: count, boxes.left + offset, boxes.right + offset, scratch: nil) { return false }
                }
            case let .existential(offset, _, layout):
                let l = layout.project(top.left + offset), r = layout.project(top.right + offset)
                if l.type != r.type { return false }
                if l.value == r.value { continue }
                let type = unsafeBitCast(l.type, to: Any.Type.self)
                let count = Witnesses.of(type).size
                guard case let .ready(dynamic) = fetch(type, lowByte: mode, synchronously: synchronously) else {
                    if !bytesEqual(l.value, r.value, count) { return false }
                    continue
                }
                if !enter(dynamic, count: count, l.value, r.value, scratch: nil) { return false }
            }
        }
        return true
    }

    /// The box pointers of an indirect case of `layout`, read from projected copies of the two values.
    private static func projectedBoxes(_ layout: EnumLayout, _ l: UnsafeRawPointer,
                                       _ r: UnsafeRawPointer) -> (left: UnsafeRawPointer, right: UnsafeRawPointer) {
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: max(layout.size, 1), alignment: layout.alignment)
        defer { scratch.deallocate() }
        scratch.copyMemory(from: l, byteCount: layout.size)
        layout.project(scratch)
        let left = scratch.load(as: UnsafeRawPointer.self)
        scratch.copyMemory(from: r, byteCount: layout.size)
        layout.project(scratch)
        return (left, scratch.load(as: UnsafeRawPointer.self))
    }

    // MARK: - Building

    private struct Key: Hashable {
        let type: ObjectIdentifier
        let mode: UInt8
    }

    /// A built layout; `nil` when the type has none.
    private struct Entry {
        let layout: Layout?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var layouts: [Key: Entry] = [:]

    /// What a layout is made of before it is built: the fields of a struct or tuple, or the payload cases of an enum.
    private enum Parts {
        case fields([(offset: Int, type: Any.Type, isStrong: Bool)])
        case cases([(payload: Any.Type, isIndirect: Bool)])
    }

    /// Builds the layout of `root` and of every field and inline payload inside it, in post-order with an explicit stack.
    private static func build(_ root: Any.Type, mode: UInt8, into built: inout [Key: Entry]) -> Layout? {
        var stack: [(type: Any.Type, parts: Parts?)] = [(root, nil)]
        func known(_ type: Any.Type) -> Entry? {
            let key = Key(type: ObjectIdentifier(type), mode: mode)
            if let entry = built[key] { return entry }
            lock.lock()
            defer { lock.unlock() }
            return layouts[key]
        }
        while let (type, expanded) = stack.popLast() {
            let key = Key(type: ObjectIdentifier(type), mode: mode)
            if built[key] != nil { continue }
            if let parts = expanded {
                built[key] = Entry(layout: assemble(type, parts, mode: mode, known: { known($0)!.layout }))
                continue
            }
            if let entry = known(type) {
                built[key] = entry
                continue
            }
            switch decompose(type, mode: mode) {
            case let .leaf(layout):
                built[key] = Entry(layout: layout)
            case let .parts(parts):
                stack.append((type, parts))
                switch parts {
                case let .fields(fields):
                    for field in fields.reversed() where field.isStrong && known(field.type) == nil {
                        stack.append((field.type, nil))
                    }
                case let .cases(cases):
                    for item in cases.reversed() where !item.isIndirect && known(item.payload) == nil {
                        stack.append((item.payload, nil))
                    }
                }
            }
        }
        return built[Key(type: ObjectIdentifier(root), mode: mode)]!.layout
    }

    private enum Decomposed {
        case leaf(Layout?)
        case parts(Parts)
    }

    /// The layout of `type` if it needs no other layout, or what it is made of.
    private static func decompose(_ type: Any.Type, mode: UInt8) -> Decomposed {
        let size = Witnesses.of(type).size
        if size == 0 { return .leaf(nil) }
        let isPOD = TypeLayout.isPOD(type)
        if mode >= (isPOD ? 3 : 2), let equal = equatableItem(type) {
            return .leaf(.program(Program(items: [.equals(offset: 0, count: size, compare: equal)])))
        }
        switch TypeLayout.kind(of: type) {
        case .reference:
            return .leaf(nil)
        case .structure, .tuple:
            let count = recursiveChildCount(type)
            guard count > 0 else { return .leaf(.bytes(size)) }
            var fields: [(offset: Int, type: Any.Type, isStrong: Bool)] = []
            fields.reserveCapacity(count)
            for index in 0..<count {
                var metadata = FieldReflectionMetadata()
                let fieldType = recursiveChildMetadata(type, index: index, fieldMetadata: &metadata)
                metadata.freeName?(metadata.name)
                let isStrong = metadata.flags & 0xFF != 0           // `_FieldReflectionMetadata.isStrong`
                fields.append((recursiveChildOffset(type, index: index), fieldType, isStrong))
            }
            return .parts(.fields(fields))
        case .enumeration, .optional:
            var cases: [(payload: Any.Type, isIndirect: Bool)] = []
            let complete = forEachEnumPayloadRecord(of: type) { _, _, payload, isIndirect in
                cases.append((payload, isIndirect))
                return true
            }
            guard complete else { return .leaf(.bytes(size)) }      // the visit fails: the bytes
            return .parts(.cases(cases))
        case .existential:
            let flags = unsafeBitCast(type, to: UnsafeRawPointer.self).load(fromByteOffset: 8, as: UInt32.self)
            let isClassBound = flags & 0x8000_0000 == 0             // `ExistentialTypeFlags`: the bit is set when not class-bound
            let isError = (flags & 0x3F00_0000) >> 24 == 1          // the special protocol `Error`: a box of its own
            if mode == 0 || (mode == 1 && isClassBound) || isError { return .leaf(.bytes(size)) }
            return .leaf(.program(Program(items: [.existential(offset: 0, count: size, ExistentialLayout(isClassBound: isClassBound))])))
        case .function, .other:
            return .leaf(.bytes(size))
        }
    }

    /// Builds a struct, a tuple or an enum from the layouts of its parts, and warms each field's entry, as native's synchronous fetch.
    private static func assemble(_ type: Any.Type, _ parts: Parts, mode: UInt8, known: (Any.Type) -> Layout?) -> Layout? {
        let size = Witnesses.of(type).size
        switch parts {
        case let .fields(fields):
            var items: [Program.Item] = []
            for field in fields {
                let fieldSize = Witnesses.of(field.type).size
                if fieldSize == 0 { continue }
                guard field.isStrong else {
                    items.append(.bytes(offset: field.offset, count: fieldSize))
                    continue
                }
                _ = ComparisonLayoutCache.shared.fetch(field.type, lowByte: mode, synchronously: true)
                switch known(field.type) {
                case nil:
                    items.append(.bytes(offset: field.offset, count: fieldSize))
                case let .bytes(count)?:
                    items.append(.bytes(offset: field.offset, count: count))
                case let .program(program)?:
                    for item in program.items { items.append(item.moved(by: field.offset)) }
                }
            }
            return merged(items, size: size)
        case let .cases(cases):
            var layouts: [EnumLayout.Case] = []
            for item in cases {
                if item.isIndirect {
                    layouts.append(mode == 0 ? .inline(.bytes(MemoryLayout<UnsafeRawPointer>.size)) : .indirect(payload: item.payload))
                    continue
                }
                let payloadSize = Witnesses.of(item.payload).size
                if payloadSize == 0 {
                    layouts.append(.empty)
                    continue
                }
                _ = ComparisonLayoutCache.shared.fetch(item.payload, lowByte: mode, synchronously: true)
                layouts.append(.inline(known(item.payload) ?? .bytes(payloadSize)))
            }
            return .program(Program(items: [.enumeration(offset: 0, EnumLayout(type: type, cases: layouts))]))
        }
    }

    /// Merges bytes that touch; a program of bytes only is the bytes of the value.
    private static func merged(_ items: [Program.Item], size: Int) -> Layout {
        var result: [Program.Item] = []
        for item in items {
            if case let .bytes(offset, count) = item, case let .bytes(previousOffset, previousCount)? = result.last,
               previousOffset + previousCount == offset {
                result[result.count - 1] = .bytes(offset: previousOffset, count: previousCount + count)
            } else {
                result.append(item)
            }
        }
        let onlyBytes = result.allSatisfy { if case .bytes = $0 { return true } else { return false } }
        return onlyBytes ? .bytes(size) : .program(Program(items: result))
    }

    /// `==` of `type`, read through the storage of two values; `nil` if the type is not `Equatable`.
    private static func equatableItem(_ type: Any.Type) -> ((UnsafeRawPointer, UnsafeRawPointer) -> Bool)? {
        guard let equatable = type as? any Equatable.Type else { return nil }
        func open<E: Equatable>(_: E.Type) -> (UnsafeRawPointer, UnsafeRawPointer) -> Bool {
            { $0.assumingMemoryBound(to: E.self).pointee == $1.assumingMemoryBound(to: E.self).pointee }
        }
        return open(equatable)
    }
}

extension ComparisonLayout.Program.Item {
    /// The item for a field at `offset`.
    func moved(by offset: Int) -> Self {
        switch self {
        case let .bytes(o, count): return .bytes(offset: o + offset, count: count)
        case let .equals(o, count, compare): return .equals(offset: o + offset, count: count, compare: compare)
        case let .enumeration(o, layout): return .enumeration(offset: o + offset, layout)
        case let .existential(o, count, layout): return .existential(offset: o + offset, count: count, layout)
        }
    }
}

/// The parts of a value witness table the comparison reads.
private enum Witnesses {
    struct Table {
        var p0, p1, p2, p3, p4, p5, p6, p7: UnsafeRawPointer
        var size: Int
        var stride: Int
        var flags: UInt32
        var extraInhabitantCount: UInt32
    }

    struct EnumTable {
        var base: Table
        var getEnumTag: @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UInt32
        var destructiveProjectEnumData: @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
    }

    /// `ValueWitnessFlags::IsNonInline`: an existential holds the value in a box.
    static let isNonInline: UInt32 = 0x20000
    /// A box's `HeapObject` header: metadata and reference counts.
    static let heapHeaderSize = 2 * MemoryLayout<UnsafeRawPointer>.size

    static func table(_ metadata: UnsafeRawPointer) -> UnsafePointer<Table> {
        metadata.load(fromByteOffset: -MemoryLayout<UnsafeRawPointer>.size, as: UnsafePointer<Table>.self)
    }

    static func enumTable(_ metadata: UnsafeRawPointer) -> EnumTable {
        metadata.load(fromByteOffset: -MemoryLayout<UnsafeRawPointer>.size, as: UnsafePointer<EnumTable>.self).pointee
    }

    static func flags(_ metadata: UnsafeRawPointer) -> UInt32 { table(metadata).pointee.flags }

    static func of(_ type: Any.Type) -> (size: Int, alignment: Int) {
        let table = table(unsafeBitCast(type, to: UnsafeRawPointer.self)).pointee
        return (table.size, Int(table.flags & 0xFF) + 1)
    }
}
