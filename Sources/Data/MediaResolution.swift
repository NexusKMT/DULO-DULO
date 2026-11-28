/// Outcome of resolving one catalog identity into a temporary media lease.
enum MediaResolution {
    case ready(Lease<ResolvedMedia>)
    case notFound
    /// The wire failed in a way a retry can fix (network, HTTP status, bad payload).
    case transient
    case cancelled
}
