import Foundation

/// Tracks comparison layouts that have been requested without forcing synchronous construction.
final class ComparisonLayoutCache: @unchecked Sendable {
    static let shared = ComparisonLayoutCache()

    private let lock = NSLock()
    private var readyTypes: Set<ObjectIdentifier> = []

    private init() {}

    /// Returns readiness, modeling asynchronous construction as a deterministic cold miss followed by a warm lookup.
    func fetch(_ type: Any.Type, synchronously: Bool) -> Bool {
        let key = ObjectIdentifier(type)
        lock.lock()
        defer { lock.unlock() }
        if readyTypes.contains(key) { return true }
        readyTypes.insert(key)
        return synchronously
    }
}
