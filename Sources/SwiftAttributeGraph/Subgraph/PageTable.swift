/// The page table of a graph, as native AttributeGraph keeps it (`ver35`, `ver36`, `ver37`): pages of 512 bytes numbered from 1, a subgraph takes one when
/// its next allocation does not fit in the page it is filling, and gives all of them back when it is freed; the lowest page that was given back is
/// taken first. What was left at the end of a page it left behind stays as a free block for a later request of the same size class.
///
/// A class so that ``SubgraphTable``, which the compiler copies whole in some calls, holds one reference and not one field per piece of state.
final class PageTable {
    /// The page a subgraph is filling now, the first page it took, and the others (rare). 0 means none.
    private var current: [UInt32] = []
    private var first: [UInt32] = []
    private var more: [Int: [UInt32]] = [:]
    /// What was left at the end of the pages a subgraph left behind: size, index of the page among the subgraph's own, and position in it.
    private var remnants: [Int: [(size: Int32, page: Int32, start: Int32)]] = [:]
    private var next: UInt32 = 1
    private var free: [UInt32] = []   // a binary min-heap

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

    /// Takes a block of at most 16 bytes from what a page left, if one has exactly the size class asked for and the right alignment (the most
    /// recent first; a request of at most 16 bytes never looks further than the few kept).
    func takeRemnant(of subgraph: Int, bytes: Int32, align: Int32) -> (page: Int32, start: Int32)? {
        guard !remnants.isEmpty, var blocks = remnants[subgraph] else { return nil }
        let sizeClass = (bytes + 3) & ~3
        guard let k = blocks.lastIndex(where: { $0.size == sizeClass && $0.start & (align - 1) == 0 }) else { return nil }
        let block = blocks.remove(at: k)
        remnants[subgraph] = blocks.isEmpty ? nil : blocks
        return (block.page, block.start)
    }

    /// The subgraph leaves its page `local` with `offset` bytes used and starts another. Only what a request of at most 16 bytes can use is kept,
    /// and no more than eight blocks per subgraph.
    func leave(subgraph: Int, local: Int32, offset: Int32) {
        let size = (512 - offset) & ~3
        guard size >= 4, size <= 16 else { return }
        var blocks = remnants.removeValue(forKey: subgraph) ?? []
        if blocks.count == 8 { blocks.removeFirst() }
        blocks.append((size: size, page: local, start: offset))
        remnants[subgraph] = blocks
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
        remnants.removeValue(forKey: subgraph)
    }
}
