import Foundation


struct DouyinClient {
    enum Failure: Error, Equatable {
        case notFound
        case network
        case http
        case malformed
    }

    static let shared = DouyinClient()

    static let requestTimeout: TimeInterval = 12

    let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    init() {
        self.init(session: URLSession(configuration: Self.makeConfiguration()))
    }

    func content(for awemeId: String) async throws -> PlayableMedia {
        let request = try Self.detailRequest(awemeId: awemeId)
        let data = try await fetch(request)
        return try Self.content(fromDetail: data, awemeId: awemeId)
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
            throw Failure.http
        }
        return data
    }


    static func detailRequest(awemeId: String) throws -> URLRequest {
        guard isPlausible(awemeId: awemeId) else { throw Failure.notFound }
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
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 4
        return configuration
    }

    static func isPlausible(awemeId: String) -> Bool {
        !awemeId.isEmpty && awemeId.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter) }
    }


    static func content(fromDetail data: Data, awemeId: String) throws -> PlayableMedia {
        let envelope: DetailEnvelope
        do {
            envelope = try JSONDecoder().decode(DetailEnvelope.self, from: data)
        } catch {
            throw Failure.malformed
        }
        guard let statusCode = envelope.statusCode else { throw Failure.notFound }
        guard statusCode == 0 else { throw Failure.notFound }
        guard let aweme = envelope.awemeDetail else { throw Failure.notFound }
        return try media(from: aweme, awemeId: awemeId)
    }

    private static func media(from aweme: Aweme, awemeId: String) throws -> PlayableMedia {
        let slides = gallerySlides(from: aweme, awemeId: awemeId)

        if let mediaType = aweme.mediaType {
            if mediaType == 4 {
                guard let video = aweme.video, let content = videoContent(video) else {
                    throw Failure.notFound
                }
                return content
            }
            if mediaType == 2 || mediaType == 42 {
                guard !slides.isEmpty else { throw Failure.notFound }
                return galleryMedia(from: aweme, slides: slides)
            }
        }

        if !slides.isEmpty {
            return galleryMedia(from: aweme, slides: slides)
        }
        if let video = aweme.video, let content = videoContent(video) {
            return content
        }
        throw Failure.notFound
    }

    private static func gallerySlides(from aweme: Aweme, awemeId: String) -> [GallerySlide] {
        var slides: [GallerySlide] = []
        for image in aweme.images ?? [] {
            guard let slide = gallerySlide(from: image, id: "\(awemeId)_\(slides.count)") else {
                continue
            }
            slides.append(slide)
        }
        return slides
    }

    private static func galleryMedia(from aweme: Aweme, slides: [GallerySlide]) -> PlayableMedia {
        let music = aweme.music?.playUrl?.urlList?.first.flatMap { URL(string: $0)?.absoluteString }
        return .images(music: music, slides: slides)
    }

    private static func videoContent(_ video: Video) -> PlayableMedia? {
        guard let url = playURL(of: video) else { return nil }
        return .video(url: url.absoluteString)
    }

    private static func gallerySlide(from image: Image, id: String) -> GallerySlide? {
        guard let raw = image.urlList?.first, !raw.isEmpty, let url = URL(string: raw) else {
            return nil
        }
        let motion = image.video.flatMap { playURL(of: $0) }?.absoluteString
        return GallerySlide(
            id: id,
            imageUrl: url.absoluteString,
            motionVideoUrl: motion,
            aspectRatio: aspectRatio(width: image.width, height: image.height)
        )
    }

    private static func aspectRatio(width: Int?, height: Int?) -> Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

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

    private static func looksLikeH265(url: String, gearName: String?) -> Bool {
        let haystack = (url + " " + (gearName ?? "")).lowercased()
        return haystack.contains("h265") || haystack.contains("hvc1") || haystack.contains("bytevc1")
    }

    private struct Rendition {
        let url: URL
        let isH265: Bool
        let bitRate: Int64
    }
}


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
    let video: Video?
    let images: [Image]?
    let music: Music?
    let mediaType: Int?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        video = try? container.decode(Video.self, forKey: .video)
        images = try? container.decode([Image].self, forKey: .images)
        music = try? container.decode(Music.self, forKey: .music)
        mediaType = container.lenientInt(.mediaType)
    }

    private enum CodingKeys: String, CodingKey {
        case video, images, music
        case mediaType = "media_type"
    }
}

private struct Video: Decodable {
    let bitRate: [BitRate]?
    let playAddr: URLList?
    let playAddrH264: URLList?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bitRate = try? container.decode([BitRate].self, forKey: .bitRate)
        playAddr = try? container.decode(URLList.self, forKey: .playAddr)
        playAddrH264 = try? container.decode(URLList.self, forKey: .playAddrH264)
    }

    private enum CodingKeys: String, CodingKey {
        case bitRate = "bit_rate"
        case playAddr = "play_addr"
        case playAddrH264 = "play_addr_h264"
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

    func lenientBool(_ key: Key) -> Bool? {
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return value != 0 }
        if let value = try? decode(String.self, forKey: key) {
            return value == "1" || value.lowercased() == "true"
        }
        return nil
    }

    func lenientString(_ key: Key) -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int64.self, forKey: key) { return String(value) }
        return nil
    }

    func stringArray(_ key: Key) -> [String]? {
        try? decode([String].self, forKey: key)
    }
}
