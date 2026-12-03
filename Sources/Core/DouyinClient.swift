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
        let started = ProcessInfo.processInfo.systemUptime
        let data: Data
        let response: URLResponse
        do {
            #if os(iOS)
            (data, response) = try await session.data(for: request, delegate: StatsNetworkDelegate.shared)
            #else
            (data, response) = try await session.data(for: request)
            #endif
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
        #if os(iOS)
        StatsModel.shared.recordDetail(
            statusCode: http.statusCode,
            milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000,
            byteCount: data.count,
            attempt: nil
        )
        #endif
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
        guard let url = playURL(of: video) else { return nil }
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

    private static func playURL(of video: Video) -> URL? {
        let allowsHEVC = FleetDeviceCatalog.allowsHEVC
        let maxResolution = FleetDeviceCatalog.maxVideoResolution
        let maxFrameRate = FleetDeviceCatalog.maxVideoFrameRate
        let renditions: [Rendition] = (video.bitRate ?? []).compactMap { stream -> Rendition? in
            guard let raw = stream.playAddr?.urlList?.first,
                  !raw.isEmpty,
                  let url = URL(string: raw) else { return nil }
            let resolution = stream.playAddr?.resEnum ?? resolutionHeight(from: stream.definition) ?? 0
            return Rendition(
                url: url,
                bitRate: stream.bitRate ?? 0,
                resolution: resolution,
                fps: stream.fps ?? 0,
                isH265: stream.isH265 ?? false,
                isVideoOnly: (stream.format ?? "").lowercased() == "dash"
            )
        }
        let candidates = renditions.filter {
            $0.resolution > 0 &&
            $0.resolution <= maxResolution &&
            $0.fps > 0 &&
            $0.fps <= maxFrameRate &&
            (!$0.isH265 || allowsHEVC) &&
            !$0.isVideoOnly
        }
        if let best = candidates.max(by: { left, right in
            if left.resolution != right.resolution {
                return left.resolution < right.resolution
            }
            if left.fps != right.fps {
                return left.fps < right.fps
            }
            return left.bitRate < right.bitRate
        }) {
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

    private struct Rendition {
        let url: URL
        let bitRate: Int64
        let resolution: Int
        let fps: Int
        let isH265: Bool
        let isVideoOnly: Bool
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
    let fps: Int?
    let playAddr: URLList?
    let definition: String?
    let isH265: Bool?
    /// "mp4" 是音画同轨，"dash" 只有视频轨；没有音轨的档不能当播放源。
    let format: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bitRate = container.lenientInt64(.bitRate)
        fps = container.lenientInt64(.fps).map(Int.init)
        isH265 = container.lenientInt64(.isH265).map { $0 != 0 }
        format = try container.decodeIfPresent(String.self, forKey: .format)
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
        case fps = "FPS"
        case playAddr = "play_addr"
        case videoExtra = "video_extra"
        case isH265 = "is_h265"
        case format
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
    let resEnum: Int?

    private enum CodingKeys: String, CodingKey {
        case urlList = "url_list"
        case resEnum = "res_enum"
    }
}

private extension KeyedDecodingContainer {
    func lenientInt64(_ key: Key) -> Int64? {
        if let value = try? decode(Int64.self, forKey: key) { return value }
        if let value = try? decode(Double.self, forKey: key) { return Int64(value) }
        if let value = try? decode(String.self, forKey: key) { return Int64(value) }
        return nil
    }
}
