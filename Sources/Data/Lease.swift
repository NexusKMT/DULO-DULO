import Foundation

/// A time-bounded grant of media, mirroring the server's /resolve lease.
/// Backed by Foundation `Date`, immune to Darwin device sleep clock freeze.
struct Lease<T> {
    let value: T
    let expiresAt: Date

    /// Treat a lease as spent this far before its real expiry (60 seconds).
    static var defaultRenewalMargin: TimeInterval { 60.0 }

    init(_ value: T, expiresAt: Date) {
        self.value = value
        self.expiresAt = expiresAt
    }

    func isFresh(asOf now: Date = Date(), margin: TimeInterval = defaultRenewalMargin) -> Bool {
        now.addingTimeInterval(margin) < expiresAt
    }
}
