import Foundation

// The types in this file describe what the *client* needs — media it can play —
// not what any server used to hand over.

/// Playable content for one Douyin aweme id.
enum MediaContent: Equatable {
    case video(url: URL, cover: URL?, width: Int, height: Int)

    /// A 图文 post. `slides` is never empty; `music` is the background track that
    /// loops while the slides show.
    case images(slides: [ImageSlide], music: URL?)
}

/// One slide of an image post. Live Photos carry a `motionUrl` the slide loops as
/// video instead of showing the still.
struct ImageSlide: Equatable {
    let imageUrl: URL
    let motionUrl: URL?
    /// The slide's own `width / height`, exact. `nil` when upstream omitted the
    /// dimensions — the caller then fits the slide instead of guessing.
    let aspectRatio: Double?
}

extension MediaContent {
    /// When the CDN-signed URLs inside this content stop working, read from the
    /// `x-expires` query parameter Douyin puts on them.
    ///
    /// This is the earliest expiry across every URL in the content, because one
    /// dead URL (a slide, the track, the cover) is enough to need a re-resolve.
    /// `nil` when no URL carries `x-expires`: callers should then fall back to
    /// their own horizon (30 minutes matches what Douyin signs for).
    var expiresAt: Date? {
        signedUrls.compactMap { douyinExpiry(of: $0) }.min()
    }

    /// Every URL that has to stay alive for this content to render.
    var signedUrls: [URL] {
        switch self {
        case .video(let url, let cover, _, _):
            return [url] + (cover.map { [$0] } ?? [])
        case .images(let slides, let music):
            let stills = slides.map(\.imageUrl)
            let motions = slides.compactMap(\.motionUrl)
            return stills + motions + (music.map { [$0] } ?? [])
        }
    }
}

/// Resolves one Douyin aweme id into playable content, in-app.
///
/// One wire: the nec-fronted detail route. The app speaks plain HTTP to Caddy
/// on the LAN (`/detail/{id}`); the douyin-facing consumer shape — path, query,
/// UA, and the `open.douyin.com` Origin/Referer pair the Argus gate actually
/// checks — lives in `/srv/dulo-static/Caddyfile`, so a profile change is a
/// Caddyfile edit, never an app release.
///
/// Why not the app feed that preceded it (measured 2026-11-28): the feed
/// assembles a recommendation list per call — 2.6–3.3 s server-side, ~5% of
/// requested ids simply not in the response, and a single 540p H.265 gear. The
/// detail lookup is exact (661 ms server-side), carries a full rendition
/// ladder with H.264, and serves 图文 with music.
///
/// Nothing is cached here: every call mints fresh, expiring CDN URLs, which is
/// what the deleted server did on the app's behalf.
struct DouyinClient {
    /// Why a resolve produced no content. Kept this small on purpose: a caller
    /// either skips the post (`.notFound`) or retries later (everything else).
    enum Failure: Error, Equatable {
        case notFound
        case network
        case http(Int)
        case malformed
    }

    static let shared = DouyinClient()

    /// 12 s: the fronted wire answers in well under a second warm; the budget
    /// covers one cold upstream handshake without hanging a page on a dead LAN
    /// box forever.
    static let requestTimeout: TimeInterval = 12

    let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    init() {
        self.init(session: URLSession(configuration: Self.makeConfiguration()))
    }

    /// Resolves `awemeId` into playable content.
    ///
    /// - Throws: `Failure` for any outcome that is not content. A cancelled task
    ///   surfaces as `CancellationError` rather than `.network`, so a caller can
    ///   tell "the page scrolled away" from "the wire is unreachable".
    func content(for awemeId: String) async throws -> MediaContent {
        // One request on one wire. No fallback chain to hide behind: a miss
        // here is a real miss, and Cancellation propagates untouched.
        let request = try Self.detailRequest(awemeId: awemeId)
        let data = try await fetch(request)
        return try Self.content(fromDetail: data)
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.network
        }
        guard let http = response as? HTTPURLResponse else {
            throw Failure.network
        }
        guard http.statusCode == 200 else {
            throw Failure.http(http.statusCode)
        }
        return data
    }

    // MARK: - Request shape
    //
    // Internal, not private: `DouyinClientTests` asserts the exact LAN shape
    // here. The upstream shape is Caddy's to own — see the wire notes below.

    static func detailRequest(awemeId: String) throws -> URLRequest {
        guard isPlausible(awemeId: awemeId) else { throw Failure.notFound }
        // A plain LAN GET: the douyin-facing shape (path, query, UA, and the
        // open.douyin.com Origin/Referer the Argus gate switches on) is pinned
        // in nec's Caddyfile, so the app cannot get it wrong or drift it.
        guard var components = URLComponents(string: AppSettings.assetsBaseUrl) else {
            throw Failure.malformed
        }
        components.path = "/detail/\(awemeId)"
        guard let url = components.url else { throw Failure.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = requestTimeout
        request.setValue("application/json", forHTTPHeaderField: "accept")
        return request
    }

    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        // The wire is the LAN route; the douyin-facing identity is Caddy's.
        // Cookie-less and cache-less still: signed URLs expire, and a lease
        // is only ever a fresh mint.
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // There is no local-network prompt on this path: fail fast when offline.
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }

    static func isPlausible(awemeId: String) -> Bool {
        !awemeId.isEmpty && awemeId.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }
    }

    // MARK: - Decoding
    //
    // Internal, not private: these are the pure seams `DouyinClientTests` drives
    // with fixture bodies. The DTOs they decode stay private to this file.

    /// Maps a `/aweme/v1/web/aweme/detail/` body — as the fronted route relays
    /// it — onto content.
    static func content(fromDetail data: Data) throws -> MediaContent {
        let envelope: DetailEnvelope
        do {
            envelope = try JSONDecoder().decode(DetailEnvelope.self, from: data)
        } catch {
            throw Failure.malformed
        }
        // A 200 whose body has no `status_code` is Douyin's soft block: the
        // identity is burnt, the aweme is not gone. Nothing usable in the body.
        guard let statusCode = envelope.statusCode else { throw Failure.notFound }
        guard statusCode == 0 else { throw Failure.notFound }
        guard let aweme = envelope.awemeDetail else { throw Failure.notFound }
        return try media(from: aweme)
    }

    private static func media(from aweme: Aweme) throws -> MediaContent {
        // An image post sometimes carries a `video` block (the rendered track);
        // images win, exactly like the post's own player does.
        let slides = (aweme.images ?? []).compactMap { slide(from: $0) }
        if !slides.isEmpty {
            let music = aweme.music?.playUrl?.urlList?.first.flatMap { URL(string: $0) }
            return .images(slides: slides, music: music)
        }
        if let video = aweme.video, let content = videoContent(video) {
            return content
        }
        throw Failure.notFound
    }

    private static func videoContent(_ video: Video) -> MediaContent? {
        guard let url = playURL(of: video) else { return nil }
        let cover = firstURL([video.originCover, video.dynamicCover, video.cover])
        return .video(
            url: url,
            cover: cover,
            width: video.width ?? 0,
            height: video.height ?? 0
        )
    }

    private static func slide(from image: Image) -> ImageSlide? {
        guard let raw = image.urlList?.first, !raw.isEmpty, let url = URL(string: raw) else {
            return nil
        }
        let motion = image.video?.playAddr?.urlList?.first.flatMap { URL(string: $0) }
        return ImageSlide(
            imageUrl: url,
            motionUrl: motion,
            aspectRatio: aspectRatio(width: image.width, height: image.height)
        )
    }

    /// A slide's own geometry from its real pixel size. Exact, not quantized: the
    /// one decision the app makes from it is fit-vs-fill at ratio 1.
    private static func aspectRatio(width: Int?, height: Int?) -> Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    /// Highest-bitrate **H.264** rendition, then `play_addr_h264`, then `play_addr`.
    ///
    /// Never an H.265 URL. Every payload inspected in production (39/39) exposes an
    /// H.265-only `bit_rate` list, so "sort H.265 last" silently handed HEVC to a
    /// fleet whose hardware policy is H.264; the post then failed to play and the
    /// pager re-resolved it forever. `play_addr_h264` was there the whole time and
    /// was never read.
    private static func playURL(of video: Video) -> URL? {
        let renditions: [Rendition] = (video.bitRate ?? []).compactMap { stream -> Rendition? in
            guard let raw = stream.playAddr?.urlList?.first,
                  !raw.isEmpty,
                  let url = URL(string: raw) else { return nil }
            let flagged = stream.isH265 ?? false
            return Rendition(
                url: url,
                isH265: flagged || looksLikeH265(url: raw, gearName: stream.gearName),
                bitRate: stream.bitRate ?? 0
            )
        }
        let h264 = renditions.filter { !$0.isH265 }
        if let best = h264.max(by: { $0.bitRate < $1.bitRate }) { return best.url }
        if let raw = video.playAddrH264?.urlList?.first, !raw.isEmpty, let url = URL(string: raw) {
            return url
        }
        guard let raw = video.playAddr?.urlList?.first, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    /// Douyin flags H.265 in the bitrate record, but not always: the rendition's
    /// own URL and gear name carry it too (`bytevc1` is Douyin's H.265 name).
    private static func looksLikeH265(url: String, gearName: String?) -> Bool {
        let haystack = (url + " " + (gearName ?? "")).lowercased()
        return haystack.contains("h265") || haystack.contains("hvc1") || haystack.contains("bytevc1")
    }

    private static func firstURL(_ holders: [URLList?]) -> URL? {
        for holder in holders {
            if let raw = holder?.urlList?.first, !raw.isEmpty, let url = URL(string: raw) {
                return url
            }
        }
        return nil
    }

    private struct Rendition {
        let url: URL
        let isH265: Bool
        let bitRate: Int64
    }
}

// MARK: - Expiry

/// Reads Douyin's `x-expires` (epoch seconds) off a signed CDN URL.
private func douyinExpiry(of url: URL) -> Date? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let raw = components.queryItems?.first(where: { $0.name == "x-expires" })?.value,
          let seconds = Double(raw),
          seconds.isFinite,
          seconds > 0 else { return nil }
    return Date(timeIntervalSince1970: seconds)
}

// MARK: - Wire format (private to this file)
//
// Every field Douyin may omit, renumber or return as a string is read leniently:
// one unexpected field type must not turn a resolvable post into `.malformed`.

private struct DetailEnvelope: Decodable {
    let statusCode: Int?
    let awemeDetail: Aweme?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusCode = container.lenientInt(.statusCode)
        awemeDetail = try? container.decode(Aweme.self, forKey: .awemeDetail)
    }

    private enum CodingKeys: String, CodingKey {
        case statusCode = "status_code"
        case awemeDetail = "aweme_detail"
    }
}

private struct Aweme: Decodable {
    let awemeId: String?
    let video: Video?
    let images: [Image]?
    let music: Music?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        awemeId = container.lenientString(.awemeId)
        video = try? container.decode(Video.self, forKey: .video)
        images = try? container.decode([Image].self, forKey: .images)
        music = try? container.decode(Music.self, forKey: .music)
    }

    private enum CodingKeys: String, CodingKey {
        case awemeId = "aweme_id"
        case video, images, music
    }
}

private struct Video: Decodable {
    let width: Int?
    let height: Int?
    let bitRate: [BitRate]?
    let playAddr: URLList?
    /// H.264 address. Present on every payload inspected, including the ones whose
    /// `bit_rate` list is H.265-only.
    let playAddrH264: URLList?
    let originCover: URLList?
    let dynamicCover: URLList?
    let cover: URLList?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        width = container.lenientInt(.width)
        height = container.lenientInt(.height)
        bitRate = try? container.decode([BitRate].self, forKey: .bitRate)
        playAddr = try? container.decode(URLList.self, forKey: .playAddr)
        playAddrH264 = try? container.decode(URLList.self, forKey: .playAddrH264)
        originCover = try? container.decode(URLList.self, forKey: .originCover)
        dynamicCover = try? container.decode(URLList.self, forKey: .dynamicCover)
        cover = try? container.decode(URLList.self, forKey: .cover)
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, cover
        case bitRate = "bit_rate"
        case playAddr = "play_addr"
        case playAddrH264 = "play_addr_h264"
        case originCover = "origin_cover"
        case dynamicCover = "dynamic_cover"
    }
}

private struct BitRate: Decodable {
    let bitRate: Int64?
    let gearName: String?
    let isH265: Bool?
    let playAddr: URLList?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bitRate = container.lenientInt64(.bitRate)
        gearName = container.lenientString(.gearName)
        isH265 = container.lenientBool(.isH265)
        playAddr = try? container.decode(URLList.self, forKey: .playAddr)
    }

    private enum CodingKeys: String, CodingKey {
        case bitRate = "bit_rate"
        case gearName = "gear_name"
        case isH265 = "is_h265"
        case playAddr = "play_addr"
    }
}

private struct Image: Decodable {
    let urlList: [String]?
    let width: Int?
    let height: Int?
    /// Present on Live Photos: the motion clip the slide loops.
    let video: Video?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        urlList = container.stringArray(.urlList)
        width = container.lenientInt(.width)
        height = container.lenientInt(.height)
        video = try? container.decode(Video.self, forKey: .video)
    }

    private enum CodingKeys: String, CodingKey {
        case urlList = "url_list"
        case width, height, video
    }
}

private struct Music: Decodable {
    let playUrl: URLList?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playUrl = try? container.decode(URLList.self, forKey: .playUrl)
    }

    private enum CodingKeys: String, CodingKey {
        case playUrl = "play_url"
    }
}

/// The `{ "url_list": [...] }` shape every CDN reference uses — covers, covers'
/// motion twins, play addresses, music, slide images.
private struct URLList: Decodable {
    let urlList: [String]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        urlList = container.stringArray(.urlList)
    }

    private enum CodingKeys: String, CodingKey {
        case urlList = "url_list"
    }
}

private extension KeyedDecodingContainer {
    func lenientInt(_ key: Key) -> Int? {
        if let value = try? decode(Int.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key) { return Int(value) }
        if let value = try? decode(String.self, forKey: key) { return Int(value) }
        return nil
    }

    func lenientInt64(_ key: Key) -> Int64? {
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key) { return Int64(value) }
        if let value = try? decode(String.self, forKey: key) { return Int64(value) }
        return nil
    }

    /// `is_h265` arrives as `true`, as `1`, and (sometimes) as `"1"`.
    func lenientBool(_ key: Key) -> Bool? {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(String.self, forKey: key) {
            return value == "1" || value.lowercased() == "true"
        }
        return nil
    }

    /// `aweme_id` is a string in the web payload and a number in some mirrors.
    func lenientString(_ key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int64.self, forKey: key) { return String(value) }
        return nil
    }

    func stringArray(_ key: Key) -> [String]? {
        try? decode([String].self, forKey: key)
    }
}

// MARK: - The wire, end to end
//
// App side (this file): a plain GET to `{assetsBase}/detail/{aweme_id}` on the
// LAN. No douyin headers, no query building, nothing to get wrong.
//
// Server side (/srv/dulo-static/Caddyfile, on nec): `/detail/{id}` rewrites to
// `www.douyin.com/aweme/v1/web/aweme/detail/?aweme_id={id}&aid=6383` and pins
// the upstream headers — a current desktop Chrome UA plus
// `Origin/Referer: https://open.douyin.com`.
//
// Why that pair is load-bearing (isolated 2026-11-28, same egress, same
// cookies): the Argus gate on the detail endpoint switches on the
// Origin/Referer — not on parameters, not on cookies. `open.douyin.com` selects
// the open-platform consumer profile, which Douyin serves anonymously because
// third-party embeds cannot mint UIFIDs. The web-client profile (`www.douyin.com`
// or no Origin) demands the uifid + signature stack and answers
// `403 Uifid Not Found` / `403 Sign Invalid`. Fat parameters and a ttwid cookie
// both ride along fine behind the open Origin; the "parameter set trips the
// gate" story that once deleted this whole path was a misattribution.
//
// Failure ladder the app can see: `.http(502/504)` — Caddy could not reach
// douyin; `.notFound` with a 200 and a `status_code != 0` — douyin's own
// "no such aweme" (sc=5 on garbage ids); `.notFound` with a 200 and no
// `status_code` at all — the soft block, i.e. the profile is being tightened;
// `.malformed` — not JSON. If the slim profile dies, the fix is a Caddyfile
// edit (swap the consumer profile, attach the browser-minted uifid, or add a
// feed route server-side) — never an app release.
