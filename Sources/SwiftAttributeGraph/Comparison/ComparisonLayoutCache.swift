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

    private let lock = NSLock()
    private var readyTypes: Set<ObjectIdentifier> = []

    private init() {}

    /// `AG_ASYNC_LAYOUTS`, read once per process as native reads it (`TypeDescriptorCache::fetch`, `$_0`): unset or nonzero builds
    /// layouts in the background, `0` builds them on the first request.
    static let buildsLayoutsAsynchronously: Bool = {
        // `getenv` and `atoi`, as native: `ProcessInfo.environment` copies the whole environment, ~85 µs on the first write [O].
        guard let value = getenv("AG_ASYNC_LAYOUTS") else { return true }
        return atoi(value) != 0
    }()

    /// Returns readiness, modeling asynchronous construction as a deterministic cold miss followed by a warm lookup.
    /// The cache is the process's, keyed by type, as native's (`TypeDescriptorCache`, keyed by the type and the low byte of the
    /// options): its users are the mode-3 comparisons, `compareValues(_:_:options:)` and a stored value (``ValueComparator``).
    func fetch(_ type: Any.Type, synchronously: Bool) -> Bool {
        let key = ObjectIdentifier(type)
        lock.lock()
        defer { lock.unlock() }
        if readyTypes.contains(key) { return true }
        readyTypes.insert(key)
        return synchronously || !Self.buildsLayoutsAsynchronously
    }
}
