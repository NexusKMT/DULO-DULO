import Foundation

/// Any failure whose message is worth showing to the user verbatim.
struct MediaException: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Reads the media manifest and mints media leases from the configured HTTP
/// server. One shared URLSession for the process: Dulo has exactly one
/// destination (the manifest server).
struct MediaClient {
    static let shared = MediaClient()

    let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20 // OkHttp read timeout.
        config.httpMaximumConnectionsPerHost = 10
        config.httpShouldSetCookies = false
        // First launch may present the local-network permission alert. Without
        // this, the request is denied immediately and the feed never loads
        // until the user taps Retry.
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    // MARK: - Sharded manifest

    /// Fetches `manifest.index.json`. Deliberately not cached: 7 KB revalidated on
    /// every launch is cheaper than reasoning about a stale table of contents.
    func loadManifestIndex(baseUrl: String) async throws -> ManifestIndex {
        let base = try Self.serverBase(baseUrl)
        let url = base.appendingPathComponent("manifest.index.json")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw MediaException("分片索引不可用: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let index = try JSONDecoder().decode(ManifestIndex.self, from: data)
        guard index.isUsable else { throw MediaException("分片索引版本不支持") }
        return index
    }

    /// Fetches one shard and returns its items in manifest order.
    func loadShard(_ shard: ShardRef, baseUrl: String) async throws -> [VideoItem] {
        let base = try Self.serverBase(baseUrl)
        let url = base.appendingPathComponent(shard.p)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw MediaException("分片读取失败: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let shard = try JSONDecoder().decode(ManifestShard.self, from: data)
        return shard.items.map { VideoItem(id: $0.id, title: $0.title, aspectRatio: $0.ar) }
    }

    /// Parses `baseUrl` into a valid http(s) URL without trailing slash,
    /// mirroring OkHttp's `toHttpUrlOrNull`.
    private static func serverBase(_ baseUrl: String) throws -> URL {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var base = URL(string: trimmed),
              let scheme = base.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              base.host != nil else {
            throw MediaException("地址格式无效")
        }
        if base.path.hasSuffix("/") {
            base = base.deletingLastPathComponent()
        }
        return base
    }
}
