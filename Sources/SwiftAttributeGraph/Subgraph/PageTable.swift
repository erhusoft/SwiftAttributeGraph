/// The page table of a graph, as native AttributeGraph keeps it (`ver35`, `ver36`, `ver37`): pages of 512 bytes numbered from 1, a subgraph takes one when
/// its next allocation does not fit in the page it is filling, and gives all of them back when it is freed; the lowest page that was given back is
/// taken first. Each subgraph keeps a list of free blocks, as native `zone` does (`_free_bytes`): what was left at the end of a page it left
/// behind and the old block of an edge vector that moved (see `SubgraphTable.reallocEdgeBlock`).
///
/// A class so that ``SubgraphTable``, which the compiler copies whole in some calls, holds one reference and not one field per piece of state.
/// Its state is reached only from the graph's own thread, through ``SubgraphTable``, so its accesses are not checked at run time, as
/// those of `GraphStorage`.
final class PageTable {
    /// The page a subgraph is filling now, the first page it took, and the others (rare). 0 means none.
    @exclusivity(unchecked) private var current: [UInt32] = []
    @exclusivity(unchecked) private var first: [UInt32] = []
    @exclusivity(unchecked) private var more: [Int: [UInt32]] = [:]
    /// The free blocks of a subgraph of one size, in three stacks by the alignment of their start (4, 8, 16 or more), the most recent
    /// last in each. `sequence` orders blocks across the stacks, so the most recent block that fits a request is the top of one of them:
    /// the same block native's list gives, found without walking it (walking one list made 100,000 rules of three inputs in a subgraph 11.6 times slower [O]).
    private struct FreeBlocks {
        var stacks: [[(page: Int32, start: Int32, sequence: UInt64)]] = [[], [], []]

        /// Removes and returns the most recent block whose start is aligned to `align`.
        mutating func take(align: Int32) -> (page: Int32, start: Int32)? {
            var stack = -1, index = -1
            var newest: UInt64 = 0
            if align > 16 {
                // Only a start aligned to 16 can qualify, and not every one does (no value or vector of the engine asks for it).
                guard let k = stacks[2].lastIndex(where: { $0.start & (align - 1) == 0 }) else { return nil }
                (stack, index) = (2, k)
            } else {
                for c in (align <= 4 ? 0 : align <= 8 ? 1 : 2)..<3 {
                    if let top = stacks[c].last, stack < 0 || top.sequence > newest { (stack, index, newest) = (c, stacks[c].count - 1, top.sequence) }
                }
                guard stack >= 0 else { return nil }
            }
            let block = stacks[stack].remove(at: index)
            return (block.page, block.start)
        }
    }
    /// The free blocks of each subgraph by size: `slots` maps a key (the subgraph in the high bits, the size in the low 32) to a place in
    /// `pool`, which holds the blocks. A place stays when it empties; `keys` lists the sizes a subgraph has places for (it grows to a subgraph only when one gives a block), and its release
    /// gives them back to `spare`. A miss reads the dictionary only: a `modify` of a missing key allocates the coroutine frame [O].
    @exclusivity(unchecked) private var slots: [Int: Int] = [:]
    @exclusivity(unchecked) private var pool: [FreeBlocks] = []
    @exclusivity(unchecked) private var spare: [Int] = []
    @exclusivity(unchecked) private var keys: [[Int32]] = []
    @exclusivity(unchecked) private var freedBlocks: UInt64 = 0
    @exclusivity(unchecked) private var next: UInt32 = 1
    @exclusivity(unchecked) private var free: [UInt32] = []   // a binary min-heap

    func addSlot() {
        current.append(0)
        first.append(0)
    }

    /// The table page of the subgraph's own page number `local`.
    func tablePage(of subgraph: Int, local: Int32, currentLocal: Int32) -> UInt32 {
        if local == currentLocal { return current[subgraph] }
        return local == 0 ? first[subgraph] : more[subgraph]![Int(local) - 1]
    }

    func currentPage(of subgraph: Int) -> UInt32 { current[subgraph] }

    /// Takes a free block for a request that may reuse one (a value of at most 16 bytes or an edge vector), as native
    /// `zone::alloc_bytes_recycle` (15.8.3 `0x1b1a4a010`): from the most recent block, the first of exactly `bytes` whose start is already
    /// aligned. Native subtracts the sizes the other way round (`subs w16, w1, w17` after `b.hi` on `size > block`, then `cmp w16, #0xff;
    /// b.ls`), so a larger block is never split [O].
    func takeRemnant(of subgraph: Int, bytes: Int32, align: Int32) -> (page: Int32, start: Int32)? {
        guard !slots.isEmpty, let place = slots[subgraph << 32 | Int(bytes)] else { return nil }
        return pool[place].take(align: align)
    }

    /// Gives a block back to the free list of the subgraph, as native does with the end of a page it leaves (`zone::alloc_slow`,
    /// `0x1b1a49cec`) and with the old block of a vector that moved (`zone::realloc_bytes`, `0x1b1a49f1c`): its start is rounded up to 4 and
    /// it is kept only if at least 8 bytes remain.
    func giveBlock(of subgraph: Int, local: Int32, start: Int32, size: Int32) {
        let aligned = (start + 3) & ~3
        let remaining = size - (aligned - start)
        guard remaining >= 8 else { return }
        freedBlocks &+= 1
        let stack = aligned & 15 == 0 ? 2 : aligned & 7 == 0 ? 1 : 0
        let key = subgraph << 32 | Int(remaining)
        let place: Int
        if let known = slots[key] {
            place = known
        } else {
            if let reused = spare.popLast() { place = reused } else { place = pool.count; pool.append(FreeBlocks()) }
            slots[key] = place
            if keys.count <= subgraph { keys.append(contentsOf: repeatElement([], count: subgraph + 1 - keys.count)) }
            keys[subgraph].append(remaining)
        }
        pool[place].stacks[stack].append((local, aligned, freedBlocks))
    }

    /// The subgraph leaves its page `local` with `offset` bytes used and starts another: what is left at the end becomes a free block.
    func leave(subgraph: Int, local: Int32, offset: Int32) {
        giveBlock(of: subgraph, local: local, start: offset, size: 512 - offset)
    }

    /// Gives the subgraph a page (the lowest free one, or a new one).
    func take(for subgraph: Int) {
        let page = takeLowest()
        if first[subgraph] == 0 { first[subgraph] = page } else { more[subgraph, default: []].append(page) }
        current[subgraph] = page
    }

    private func takeLowest() -> UInt32 {
        if free.isEmpty {
            defer { next += 1 }
            return next
        }
        let top = free[0]
        let last = free.removeLast()
        if !free.isEmpty {
            free[0] = last
            var i = 0
            let n = free.count
            while true {
                let l = 2 * i + 1, r = l + 1
                var m = i
                if l < n, free[l] < free[m] { m = l }
                if r < n, free[r] < free[m] { m = r }
                if m == i { break }
                free.swapAt(i, m)
                i = m
            }
        }
        return top
    }

    private func giveBack(_ page: UInt32) {
        free.append(page)
        var i = free.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            if free[parent] <= free[i] { break }
            free.swapAt(parent, i)
            i = parent
        }
    }

    /// The subgraph is freed: its pages go back to the table.
    func release(subgraph: Int) {
        if first[subgraph] != 0 {
            giveBack(first[subgraph])
            if let others = more.removeValue(forKey: subgraph) { for page in others { giveBack(page) } }
        }
        first[subgraph] = 0
        current[subgraph] = 0
        guard subgraph < keys.count else { return }
        for size in keys[subgraph] {
            guard let place = slots.removeValue(forKey: subgraph << 32 | Int(size)) else { continue }
            pool[place] = FreeBlocks()
            spare.append(place)
        }
        keys[subgraph].removeAll()
    }
}
