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

    static let defaultTtlSeconds: Int64 = 600 // Pre-lease-metadata servers.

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
    func loadManifestIndex(baseUrl: String) async throws -> (index: ManifestIndex, bytes: Int) {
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
        return (index, data.count)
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

    /// The manifest decoded, but with a `schema_version` this build cannot read.
    private enum DecodeFailure: Error {
        case unsupportedVersion(Int)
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

    /// Loads the identity list from `{base}/manifest.json`.
    ///
    /// Revalidation is ours, not URLSession's: `.reloadRevalidatingCacheData` is
    /// documented as unimplemented, and a 6.8MB body is over URLCache's 5% disk
    /// rule anyway. The body + sidecar live in `ManifestCache`.
    ///
    /// Telemetry (`docs/TELEMETRY.md`): one `dulo.manifest.fetch` record per call,
    /// with `cache.state` distinguishing network from 304 from disk fallback, so a
    /// free revalidation is never averaged into network latency.
    func listVideos(baseUrl: String, cache: ManifestCache = .standard()) async throws -> [VideoItem] {
        let base = try Self.serverBase(baseUrl)
        let manifestUrl = base.appendingPathComponent("manifest.json")
        let meta = cache.sidecar
        let span = Signposts.beginManifestFetch()
        defer { Signposts.endManifestFetch(span) }

        var request = URLRequest(url: manifestUrl, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        if let etag = meta?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified = meta?.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }

        let data: Data
        let http: HTTPURLResponse?
        do {
            let (body, response) = try await session.data(for: request)
            data = body
            http = response as? HTTPURLResponse
        } catch {
            Self.record(status: nil, bytes: 0, cacheState: .network, failure: .from(error), span: span)
            throw error
        }

        switch http?.statusCode ?? 0 {
        case 304:
            guard let cached = cache.validatedBody() else {
                Self.record(status: 304, bytes: 0, cacheState: .disk, failure: .http, span: span)
                throw MediaException("媒体清单缓存不可用")
            }
            let items = try await Self.decode(cached, status: 304, cacheState: .notModified, bytes: 0, span: span)
            Signposts.emit(.manifestNotModified)
            return items
        case 200:
            let items = try await Self.decode(data, status: 200, cacheState: .network, bytes: data.count, span: span)
            // Decode before storing: a malformed payload must not evict a working cache.
            try? cache.store(
                body: data,
                etag: http?.value(forHTTPHeaderField: "ETag"),
                lastModified: http?.value(forHTTPHeaderField: "Last-Modified")
            )
            return items
        default:
            if let cached = cache.validatedBody() {
                return try await Self.decode(
                    cached,
                    status: http?.statusCode,
                    cacheState: .disk,
                    bytes: 0,
                    span: span,
                    failure: .http
                )
            }
            Self.record(status: http?.statusCode, bytes: 0, cacheState: .network, failure: .http, span: span)
            throw MediaException("获取媒体清单异常: HTTP \(http?.statusCode ?? 0)")
        }
    }

    private static func record(
        status: Int?,
        bytes: Int,
        cacheState: Telemetry.CacheState,
        failure: Telemetry.FailureKind? = nil,
        span: Signposts.Span
    ) {
        TelemetryClient.shared.record(Telemetry.manifestFetch(
            status: status,
            bytes: bytes,
            durationMs: span.elapsedMs,
            cacheState: cacheState,
            failure: failure
        ))
    }

    /// 6.8MB of JSON: decode off the main thread, and keep the schema gate here so
    /// a future schema fails loudly instead of rendering a half-empty feed. The
    /// decode is inside the manifest span because a 6.8MB parse is exactly the
    /// cost a `duration.ms` that only timed the socket would hide.
    private static func decode(
        _ data: Data,
        status: Int?,
        cacheState: Telemetry.CacheState,
        bytes: Int,
        span: Signposts.Span,
        failure: Telemetry.FailureKind? = nil
    ) async throws -> [VideoItem] {
        do {
            let items = try await decodeManifest(data)
            record(status: status, bytes: bytes, cacheState: cacheState, failure: failure, span: span)
            return items
        } catch DecodeFailure.unsupportedVersion(let version) {
            record(status: status, bytes: bytes, cacheState: cacheState, failure: .unsupportedVersion, span: span)
            throw MediaException("媒体清单版本不支持: \(version)")
        } catch {
            record(status: status, bytes: bytes, cacheState: cacheState, failure: .decoding, span: span)
            throw error
        }
    }

    private static func decodeManifest(_ data: Data) async throws -> [VideoItem] {
        try await Task.detached(priority: .utility) {
            let manifest = try JSONDecoder().decode(ManifestResponse.self, from: data)
            if manifest.schemaVersion != 1 {
                throw DecodeFailure.unsupportedVersion(manifest.schemaVersion)
            }
            return manifest.items.map { VideoItem(id: $0.id, title: $0.title, aspectRatio: $0.ar) }
        }.value
    }

}

private extension URL {
    func appendingQueryItems(_ queryItems: [URLQueryItem]) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
        var existing = components?.queryItems ?? []
        existing.append(contentsOf: queryItems)
        components?.queryItems = existing
        return components?.url ?? self
    }
}
