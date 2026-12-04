import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import ucrt
#endif

/// Tracks comparison layouts that have been requested without forcing synchronous construction.
final class ComparisonLayoutCache: @unchecked Sendable {
    static let shared = ComparisonLayoutCache()

    /// An entry: the type and the comparison mode, as native keys `TypeDescriptorCache` by the type and the low byte of the options
    /// (`0x1b1a62c90`: `orr x1, x21, x20` with `w21 = options & 0xff`). Each mode has its own cold miss: a request in one mode warms no
    /// other (`Results/LayoutCacheKey-2026-12-03`: after `compareValues(options: 0x102)` a mode-3 write is still cold).
    private struct Key: Hashable {
        let type: ObjectIdentifier
        let mode: UInt8
    }

    private let lock = NSLock()
    private var readyKeys: Set<Key> = []
    /// Background mode only: the entries queued and not built yet, the queue in order, whether it is running, and its runs.
    private var pendingKeys: Set<Key> = []
    private var queue: [(type: Any.Type, mode: UInt8)] = []
    private var draining = false
    private let drains = DispatchGroup()

    private init() {}

    /// `AG_ASYNC_LAYOUTS`, read once per process as native reads it (`TypeDescriptorCache::fetch`, `$_0`): unset or nonzero builds
    /// layouts in the background, `0` builds them on the first request.
    static let buildsLayoutsAsynchronously: Bool = {
        // `getenv` and `atoi`, as native: `ProcessInfo.environment` copies the whole environment, ~85 µs on the first write [O].
        guard let value = getenv("AG_ASYNC_LAYOUTS") else { return true }
        return atoi(value) != 0
    }()

    /// `SAG_BACKGROUND_LAYOUTS` (engine only, read once per process): nonzero, with asynchronous layouts, builds them on a background queue
    /// as native does, instead of publishing each one right after its miss. Off by default.
    static let buildsLayoutsInBackground: Bool = {
        guard let value = getenv("SAG_BACKGROUND_LAYOUTS") else { return false }
        return atoi(value) != 0
    }()

    /// `AG_PREFETCH_LAYOUTS` (native's own variable, read once per process as `Graph::intern_type`'s `$_0` reads it: `getenv`, then
    /// `atoi != 0`; 15.8.3 `0x1b1a5457c`): with ``buildsLayoutsInBackground``, a graph asks for the layout of a value type when it
    /// first creates an attribute of it (``ValueComparator/Cache``). Off by default in both.
    static let prefetchesLayoutsOnCreation: Bool = {
        guard let value = getenv("AG_PREFETCH_LAYOUTS") else { return false }
        return atoi(value) != 0
    }()

    /// Testing only: when set, the background queue waits for a signal before it builds anything.
    nonisolated(unsafe) static var holdBackgroundQueueForTesting: DispatchSemaphore?

    /// Waits until the background queue has built every layout queued so far.
    func waitForBackgroundLayouts() { drains.wait() }

    /// Returns readiness of the layout of `type` in `mode`, modeling asynchronous construction as a deterministic cold miss followed
    /// by a warm lookup, or, with ``buildsLayoutsInBackground``, as native does: pending until the background queue publishes it.
    /// The cache is the process's, as native's: its users are ``ComparisonLayout/fetch(_:lowByte:synchronously:)``
    /// for `compareValues`, an input write in mode 3, a native rule's output in its mode (``ValueComparator``),
    /// ``__AGPrefetchCompareValues(_:_:_:)`` and the indirect payloads and dynamic types met while comparing; and the fields of a layout
    /// being built, which it warms at once.
    func fetch(_ type: Any.Type, mode: ComparisonMode, synchronously: Bool) -> Bool {
        fetch(type, lowByte: mode.rawValue, synchronously: synchronously)
    }

    /// ``fetch(_:mode:synchronously:)`` with the low byte of the options as it comes: native keys a byte above 3 too
    /// (``__AGPrefetchCompareValues(_:_:_:)``).
    func fetch(_ type: Any.Type, lowByte: UInt8, synchronously: Bool) -> Bool {
        let key = Key(type: ObjectIdentifier(type), mode: lowByte)
        lock.lock()
        defer { lock.unlock() }
        if readyKeys.contains(key) { return true }
        guard Self.buildsLayoutsAsynchronously && Self.buildsLayoutsInBackground else {
            readyKeys.insert(key)
            return synchronously || !Self.buildsLayoutsAsynchronously
        }
        // Native finds a pending entry and returns no layout, synchronous or not; only a missing one is built at once (`0x1b1a62c90`).
        if pendingKeys.contains(key) { return false }
        if synchronously {
            readyKeys.insert(key)
            return true
        }
        pendingKeys.insert(key)
        queue.append((type, lowByte))
        if !draining {
            // Native: `dispatch_async_f(dispatch_get_global_queue(-2, 0), cache, drain_queue)` (`0x1b1a62db0`, `0x1b1a62dd0`). Swift
            // does not offer `dispatch_get_global_queue`; on macOS 15.8.3 it returns the very queue `global(qos: .utility)` returns
            // (`com.apple.root.utility-qos`; `Results/BackgroundLayouts-2026-12-03/verify-a/queue-identity`).
            draining = true
            drains.enter()
            DispatchQueue.global(qos: .utility).async { self.drain() }
        }
        return false
    }

    /// `drain_queue` (15.7.9 C `0x18a87d73c`): builds each queued layout and publishes it, until the queue is empty. Native keeps the
    /// entries in a heap and takes the highest priority first (writes and edges ask with 0, `intern_type` with -1 under `AG_PREFETCH_LAYOUTS`, a
    /// prefetch with its own), ties in no set order; the engine takes them in order of request. Not measured: it shows only with several types pending.
    private func drain() {
        if let gate = Self.holdBackgroundQueueForTesting {
            gate.wait()
            gate.signal()
        }
        while true {
            lock.lock()
            guard !queue.isEmpty else {
                draining = false
                lock.unlock()
                drains.leave()
                return
            }
            let next = queue.removeFirst()
            lock.unlock()
            _ = ComparisonLayout.layout(of: next.type, mode: next.mode)
            let key = Key(type: ObjectIdentifier(next.type), mode: next.mode)
            lock.lock()
            pendingKeys.remove(key)
            readyKeys.insert(key)
            lock.unlock()
        }
    }
}
