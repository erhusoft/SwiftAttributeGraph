import Foundation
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

    private init() {}

    /// `AG_ASYNC_LAYOUTS`, read once per process as native reads it (`TypeDescriptorCache::fetch`, `$_0`): unset or nonzero builds
    /// layouts in the background, `0` builds them on the first request.
    static let buildsLayoutsAsynchronously: Bool = {
        // `getenv` and `atoi`, as native: `ProcessInfo.environment` copies the whole environment, ~85 µs on the first write [O].
        guard let value = getenv("AG_ASYNC_LAYOUTS") else { return true }
        return atoi(value) != 0
    }()

    /// Returns readiness of the layout of `type` in `mode`, modeling asynchronous construction as a deterministic cold miss followed
    /// by a warm lookup. The cache is the process's, as native's: its users are `compareValues` in modes 2 and 3, an input write in
    /// mode 3, a native rule's output in modes 2 and 3 (``ValueComparator``) and ``__AGPrefetchCompareValues(_:_:_:)``.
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
        readyKeys.insert(key)
        return synchronously || !Self.buildsLayoutsAsynchronously
    }
}
