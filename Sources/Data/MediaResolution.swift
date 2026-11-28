/// Outcome of resolving one catalog identity into playable media.
/// Every `.ready` is a fresh mint from the detail wire: nothing here is
/// cacheable by design, and a URL that dies mid-play is handled by resolving
/// again — the client keeps no opinion about how long a mint stays valid.
enum MediaResolution {
    case ready(ResolvedMedia)
    case notFound
    /// The wire failed in a way a retry can fix (network, HTTP status, bad payload).
    case transient
    case cancelled
}
