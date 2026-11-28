import Foundation

/// Douyin's `api-play` URL carries a `line` hint that picks which CDN edge answers,
/// and the pick is a lottery: the same `video_id` measured 3.84s to first byte on
/// `line=0` (gz), 3.92s on `line=1`, 7.71s and 14.14s on `line=2` (qn). The player
/// cannot make the edges stable, but it can refuse to wait on the slow one.
///
/// This is the client-side form of two published techniques: hedging a slow tail
/// (Dean & Barroso, "The Tail at Scale", CACM 2013) and racing candidate paths
/// (Happy Eyeballs, RFC 8305). Start the candidates together, keep whichever
/// answers first, cancel the rest.
enum MediaUpstreamResolver {
    /// The three lines Douyin's own player accepts. Racing all three costs two
    /// aborted `Range: bytes=0-1` requests per cold video, which is cheaper than
    /// a fourteen-second first byte.
    static let hedgedLines = [0, 1, 2]

    /// The given URL first, then the same asset on the other lines. A URL without
    /// a `line` parameter advertises no alternative and is returned alone.
    static func candidates(for url: URL) -> [URL] {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              let index = items.firstIndex(where: { $0.name == "line" }),
              let current = Int(items[index].value ?? "") else {
            return [url]
        }
        var result = [url]
        for line in hedgedLines where line != current {
            var variant = items
            variant[index].value = String(line)
            components.queryItems = variant
            if let variantURL = components.url, !result.contains(variantURL) {
                result.append(variantURL)
            }
        }
        return result
    }

    static func line(of url: URL) -> Int? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "line" })
            .flatMap { Int($0.value ?? "") }
    }
}
