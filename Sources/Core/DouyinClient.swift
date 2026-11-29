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
        let request = Self.detailRequest(awemeId: awemeId)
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


    static func detailRequest(awemeId: String) -> URLRequest {
        let url = URL(string: "\(AppSettings.assetsBaseUrl)/detail/\(awemeId)")!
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
        guard let mediaType = aweme.mediaType else { throw Failure.notFound }

        switch mediaType {
        case 4:
            guard let video = aweme.video, let content = videoContent(video) else {
                throw Failure.notFound
            }
            return content

        case 2, 42:
            let slides = gallerySlides(from: aweme, awemeId: awemeId)
            guard !slides.isEmpty else { throw Failure.notFound }
            return galleryMedia(from: aweme, slides: slides)

        default:
            throw Failure.notFound
        }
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
        guard let url = playURL(of: video, allowsHEVC: FleetDeviceCatalog.allowsHEVC) else { return nil }
        return .video(url: url.absoluteString)
    }

    private static func gallerySlide(from image: Image, id: String) -> GallerySlide? {
        guard let raw = image.urlList?.first, !raw.isEmpty, let url = URL(string: raw) else {
            return nil
        }
        let motion = image.video.flatMap(motionURL)?.absoluteString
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

    private static func playURL(of video: Video, allowsHEVC: Bool) -> URL? {
        let renditions: [Rendition] = (video.bitRate ?? []).compactMap { stream -> Rendition? in
            guard let raw = stream.playAddr?.urlList?.first,
                  !raw.isEmpty,
                  let url = URL(string: raw) else { return nil }
            let flagged = stream.isH265 ?? false
            return Rendition(
                url: url,
                isH265: flagged || looksLikeH265(url: raw, gearName: stream.gearName),
                bitRate: stream.bitRate ?? 0,
                height: resolutionHeight(from: stream.definition)
            )
        }
        let candidates: [Rendition]
        if allowsHEVC {
            candidates = renditions.filter {
                !$0.isH265 || ($0.height ?? 0) <= FleetDeviceCatalog.maxHEVCHeight
            }
        } else {
            candidates = renditions.filter { !$0.isH265 }
        }
        if allowsHEVC {
            if let best = candidates.max(by: {
                let left = $0.height ?? 0
                let right = $1.height ?? 0
                if left != right { return left < right }
                return $0.bitRate < $1.bitRate
            }) {
                return best.url
            }
        } else if let best = candidates.max(by: { $0.bitRate < $1.bitRate }) {
            return best.url
        }
        if let raw = video.playAddrH264?.urlList?.first, !raw.isEmpty, let url = URL(string: raw) {
            return url
        }
        guard let raw = video.playAddr?.urlList?.first, !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private static func resolutionHeight(from definition: String?) -> Int? {
        guard let definition = definition?.lowercased() else { return nil }
        if definition == "4k" { return 2160 }
        let digits = definition.prefix(while: { $0.isNumber })
        return Int(String(digits))
    }

    private static func motionURL(of video: Video) -> URL? {
        guard let raw = video.playAddrH264?.urlList?.first, !raw.isEmpty else { return nil }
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
        let height: Int?
    }
}


private struct DetailEnvelope: Decodable {
    let statusCode: Int?
    let awemeDetail: Aweme?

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

    private enum CodingKeys: String, CodingKey {
        case video, images, music
        case mediaType = "media_type"
    }
}

private struct Video: Decodable {
    let bitRate: [BitRate]?
    let playAddr: URLList?
    let playAddrH264: URLList?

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
    let definition: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bitRate = container.lenientInt64(.bitRate)
        gearName = container.lenientString(.gearName)
        isH265 = container.lenientBool(.isH265)
        playAddr = try container.decodeIfPresent(URLList.self, forKey: .playAddr)
        if let raw = try? container.decode(String.self, forKey: .videoExtra),
           let data = raw.data(using: .utf8),
           let extra = try? JSONDecoder().decode(VideoExtra.self, from: data) {
            definition = extra.definition
        } else {
            definition = nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case bitRate = "bit_rate"
        case gearName = "gear_name"
        case isH265 = "is_h265"
        case playAddr = "play_addr"
        case videoExtra = "video_extra"
    }
}

private struct VideoExtra: Decodable {
    let definition: String?
}

private struct Image: Decodable {
    let urlList: [String]?
    let width: Int?
    let height: Int?
    let video: Video?

    private enum CodingKeys: String, CodingKey {
        case urlList = "url_list"
        case width, height, video
    }
}

private struct Music: Decodable {
    let playUrl: URLList?

    private enum CodingKeys: String, CodingKey {
        case playUrl = "play_url"
    }
}

private struct URLList: Decodable {
    let urlList: [String]?

    private enum CodingKeys: String, CodingKey {
        case urlList = "url_list"
    }
}

private extension KeyedDecodingContainer {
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
}
