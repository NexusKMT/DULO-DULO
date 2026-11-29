/// Outcome of resolving one catalog identity into playable media.
/// Every `.ready` is a fresh mint from the detail wire: nothing here is
/// cacheable by design, and a URL that dies mid-play is handled by resolving
/// again — the client keeps no opinion about how long a mint stays valid.
enum MediaResolution {
    case ready(ResolvedMedia)
    case notFound
    /// The resolve attempt failed (network, HTTP status, bad payload, or a
    /// cancelled task). No consumer retries on its own: the page stays black
    /// until an explicit force re-resolve.
    case failed
}
