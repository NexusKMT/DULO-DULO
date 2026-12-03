import AVFoundation
import Combine
import CoreFoundation
import CoreGraphics
import CoreMedia
import Dispatch
import Foundation

// 本文件里按 iOS 15 保守写法处理、或需要留意的符号：
// - AVAssetTrack.formatDescriptions 是 [Any]，元素为 CF 对象；本 SDK 不允许对
//   CoreFoundation 类型做 as?/as!，因此经 CFArray 的 C 接口取元素。
// - AVAsset.tracks(withMediaType:) 自 iOS 16 起标记 deprecated，但 iOS 15 确定可用，仅告警。
// - AVPlayerItemAccessLogEvent.startupTime 作为 “first frame”。
// - URLSessionTaskTransactionMetrics.countOfResponseBodyBytesReceived 的宽度用 Int64(...) 包裹。
// - DispatchSourceTimer 在 init 中挂到 DispatchQueue.main，deinit 中 cancel。

final class StatsModel: ObservableObject {
    static let shared = StatsModel()

    private enum Keys {
        static let visible = "dulo.stats.visible"
    }

    private static let labelWidth = 10
    private static let baseHost: String? = URL(string: AppSettings.assetsBaseUrl)?.host

    // MARK: - 六个分组

    @Published private(set) var feedLine: String = ""
    @Published private(set) var videoLine: String = ""
    @Published private(set) var detailLine: String = ""
    @Published private(set) var playbackLine: String = ""
    @Published private(set) var networkLine: String = ""
    @Published private(set) var sessionLine: String = ""

    @Published private(set) var isVisible: Bool = false

    var lines: [String] {
        [feedLine, videoLine, detailLine, playbackLine, networkLine, sessionLine]
    }

    // MARK: - 原始采样

    private struct Sample {
        var feedBytes: Int? = nil
        var feedItems: Int? = nil
        var feedStatus: Int? = nil
        var feedFetchMs: Double? = nil
        var feedParseMs: Double? = nil

        var videoId: String? = nil
        var videoAuthor: String? = nil

        var detailStatus: Int? = nil
        var detailMs: Double? = nil
        var detailBytes: Int? = nil
        var detailAttempt: Int? = nil

        var netCaddyBytes: Int64 = 0
        var netCDNBytes: Int64 = 0
        var netRequests: Int = 0

        var sessionItems: Int? = nil
        var sessionAuthors: Int? = nil
        var sessionRepeat: Double? = nil
    }

    private struct VideoInfo {
        var width: Int? = nil
        var height: Int? = nil
        var fps: Double? = nil
        var bitrate: Double? = nil
        var codec: String? = nil
        var aspectRatio: Double? = nil
    }

    private struct Playback {
        var startup: Double? = nil
        var stalls: Int? = nil
        var dropped: Int? = nil
        var totalFrames: Int? = nil
        var buffer: Double? = nil
        var rate: Double? = nil
        var duration: Double? = nil
    }

    private struct Lines {
        var feed: String
        var video: String
        var detail: String
        var playback: String
        var network: String
        var session: String
    }

    private let lock = NSLock()
    private var sample = Sample()

    // MARK: - 仅主线程访问

    private weak var player: AVPlayer?
    private weak var trackedItem: AVPlayerItem?
    private var videoInfo = VideoInfo()
    private var videoInfoLoaded = false
    private var ticker: DispatchSourceTimer?

    init() {
        isVisible = UserDefaults.standard.bool(forKey: Keys.visible)
        let initial = Self.makeLines(sample: Sample(), videoInfo: VideoInfo(), playback: Playback())
        feedLine = initial.feed
        videoLine = initial.video
        detailLine = initial.detail
        playbackLine = initial.playback
        networkLine = initial.network
        sessionLine = initial.session
        startTimer()
    }

    deinit {
        ticker?.cancel()
    }

    // MARK: - 对外接口

    func toggle() {
        runOnMain { [weak self] in
            guard let self = self else { return }
            self.setVisible(!self.isVisible)
        }
    }

    func setVisible(_ visible: Bool) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            if self.isVisible != visible {
                self.isVisible = visible
            }
            UserDefaults.standard.set(visible, forKey: Keys.visible)
            if visible {
                self.refresh()
            }
        }
    }

    /// 绑定当前正在播放的 AVPlayer；传 nil 解绑。播放/视频两组字段由它驱动。
    func bind(player: AVPlayer?) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            if self.player === player {
                return
            }
            self.player = player
            self.trackedItem = nil
            self.videoInfo = VideoInfo()
            self.videoInfoLoaded = false
            if self.isVisible {
                self.refresh()
            }
        }
    }

    func recordFeed(
        byteCount: Int?,
        itemCount: Int?,
        statusCode: Int?,
        fetchMilliseconds: Double?,
        parseMilliseconds: Double?
    ) {
        lock.lock()
        sample.feedBytes = byteCount
        sample.feedItems = itemCount
        sample.feedStatus = statusCode
        sample.feedFetchMs = fetchMilliseconds
        sample.feedParseMs = parseMilliseconds
        lock.unlock()
    }

    func recordVideo(id: String?, author: String?) {
        lock.lock()
        sample.videoId = id
        sample.videoAuthor = author
        lock.unlock()
    }

    func recordDetail(
        statusCode: Int?,
        milliseconds: Double?,
        byteCount: Int?,
        attempt: Int?
    ) {
        lock.lock()
        sample.detailStatus = statusCode
        sample.detailMs = milliseconds
        sample.detailBytes = byteCount
        sample.detailAttempt = attempt
        lock.unlock()
    }

    func recordNetwork(metrics: URLSessionTaskMetrics) {
        var caddy: Int64 = 0
        var cdn: Int64 = 0
        var requests = 0
        for transaction in metrics.transactionMetrics {
            requests += 1
            let bytes = Int64(transaction.countOfResponseBodyBytesReceived)
            guard bytes > 0 else { continue }
            let host = transaction.request.url?.host
            if let host = host, let baseHost = Self.baseHost, host == baseHost {
                caddy += bytes
            } else {
                cdn += bytes
            }
        }
        lock.lock()
        sample.netCaddyBytes += caddy
        sample.netCDNBytes += cdn
        sample.netRequests += requests
        lock.unlock()
    }

    func recordSession(itemCount: Int?, authorCount: Int?, repeatRatio: Double?) {
        lock.lock()
        sample.sessionItems = itemCount
        sample.sessionAuthors = authorCount
        sample.sessionRepeat = repeatRatio
        lock.unlock()
    }

    func flush() {
        refresh()
    }

    // MARK: - 刷新

    private func startTimer() {
        guard ticker == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(
            deadline: .now() + .milliseconds(500),
            repeating: .seconds(1),
            leeway: .milliseconds(100)
        )
        timer.setEventHandler { [weak self] in
            self?.refresh()
        }
        timer.resume()
        ticker = timer
    }

    private func refresh() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.refresh()
            }
            return
        }
        guard isVisible else { return }

        let item = player?.currentItem
        refreshVideoInfoIfNeeded(item: item)
        var playback = makePlayback(player: player, item: item)
        if playback.totalFrames == nil,
           playback.dropped != nil,
           let duration = playback.duration,
           duration > 0,
           let fps = videoInfo.fps,
           fps > 0 {
            let total = (duration * fps).rounded()
            if total.isFinite, total > 0, total < Double(Int.max) {
                playback.totalFrames = Int(total)
            }
        }

        lock.lock()
        let snapshot = sample
        lock.unlock()

        let lines = Self.makeLines(sample: snapshot, videoInfo: videoInfo, playback: playback)
        feedLine = lines.feed
        videoLine = lines.video
        detailLine = lines.detail
        playbackLine = lines.playback
        networkLine = lines.network
        sessionLine = lines.session
    }

    private func makePlayback(player: AVPlayer?, item: AVPlayerItem?) -> Playback {
        var playback = Playback()
        if let item = item {
            if let event = item.accessLog()?.events.last {
                playback.startup = event.startupTime
                playback.stalls = event.numberOfStalls
                playback.dropped = event.numberOfDroppedVideoFrames
            }
            playback.buffer = Self.bufferAhead(of: item)
            let duration = item.duration.seconds
            if duration.isFinite, duration > 0 {
                playback.duration = duration
            }
        }
        if let player = player {
            playback.rate = Double(player.rate)
        }
        return playback
    }

    private func refreshVideoInfoIfNeeded(item: AVPlayerItem?) {
        guard let item = item else {
            trackedItem = nil
            videoInfo = VideoInfo()
            videoInfoLoaded = false
            return
        }
        if trackedItem !== item {
            trackedItem = item
            videoInfo = VideoInfo()
            videoInfoLoaded = false
        }
        guard !videoInfoLoaded, item.status == .readyToPlay else { return }
        videoInfoLoaded = true

        var info = VideoInfo()
        let size = item.presentationSize
        if size.width > 0, size.height > 0 {
            info.width = Int(size.width.rounded())
            info.height = Int(size.height.rounded())
            info.aspectRatio = Double(size.width) / Double(size.height)
        }

        let asset = item.asset
        if let track = asset.tracks(withMediaType: .video).first {
            if info.width == nil {
                let natural = track.naturalSize
                if natural.width > 0, natural.height > 0 {
                    info.width = Int(abs(natural.width).rounded())
                    info.height = Int(abs(natural.height).rounded())
                    info.aspectRatio = Double(abs(natural.width)) / Double(abs(natural.height))
                }
            }
            if track.nominalFrameRate > 0 {
                info.fps = Double(track.nominalFrameRate)
            }
            if track.estimatedDataRate > 0 {
                info.bitrate = Double(track.estimatedDataRate)
            }
            if let description = Self.firstFormatDescription(track.formatDescriptions) {
                info.codec = Self.fourCC(CMFormatDescriptionGetMediaSubType(description))
            }
        }
        videoInfo = info
    }

    /// formatDescriptions 的元素是 CF 对象。这个 SDK 把「任何到 CoreFoundation
    /// 类型的 as?/as!」都判成编译错误，所以走 CFArray 的 C 接口取第一个元素。
    private static func firstFormatDescription(_ descriptions: [Any]) -> CMFormatDescription? {
        let array = descriptions as NSArray as CFArray
        guard CFArrayGetCount(array) > 0,
              let pointer = CFArrayGetValueAtIndex(array, 0) else {
            return nil
        }
        return Unmanaged<CMFormatDescription>.fromOpaque(pointer).takeUnretainedValue()
    }

    private static func bufferAhead(of item: AVPlayerItem) -> Double? {
        let current = item.currentTime().seconds
        guard current.isFinite else { return nil }
        var ahead: Double?
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let duration = range.duration.seconds
            guard start.isFinite, duration.isFinite, duration > 0 else { continue }
            let delta = (start + duration) - current
            guard delta.isFinite, delta > 0 else { continue }
            if let previous = ahead {
                ahead = max(previous, delta)
            } else {
                ahead = delta
            }
        }
        return ahead
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        var bytes: [UInt8] = []
        let shifts: [UInt32] = [24, 16, 8, 0]
        for shift in shifts {
            let byte = UInt8((code >> shift) & 0xFF)
            bytes.append((byte >= 32 && byte < 127) ? byte : 63)
        }
        return String(bytes: bytes, encoding: .utf8) ?? "-"
    }

    // MARK: - 格式化

    private static func makeLines(sample: Sample, videoInfo: VideoInfo, playback: Playback) -> Lines {
        let feed = label("Feed")
            + text(sample.feedBytes) + " B · "
            + text(sample.feedItems) + " items · "
            + text(sample.feedStatus) + " · fetch "
            + num(sample.feedFetchMs, digits: 0) + " ms · parse "
            + num(sample.feedParseMs, digits: 0) + " ms"

        let dimensions: String
        if let width = videoInfo.width, let height = videoInfo.height {
            dimensions = "\(width)x\(height)"
        } else {
            dimensions = "-"
        }
        let video = label("Video")
            + (sample.videoId ?? "-") + " · "
            + (sample.videoAuthor ?? "-") + " · "
            + dimensions + " · "
            + num(videoInfo.fps, digits: 0) + " fps · "
            + kbps(videoInfo.bitrate) + " kbps · "
            + (videoInfo.codec ?? "-") + " · ar "
            + num(videoInfo.aspectRatio, digits: 3)

        let detail = label("Detail")
            + "HTTP " + text(sample.detailStatus) + " · "
            + num(sample.detailMs, digits: 0) + " ms · "
            + text(sample.detailBytes) + " B · attempt "
            + text(sample.detailAttempt)

        let dropped = text(playback.dropped) + "/" + text(playback.totalFrames)
        let playbackText = label("Playback")
            + "buffer " + num(playback.buffer, digits: 1) + " s · dropped "
            + dropped + " · stalls " + text(playback.stalls)
            + " · first frame " + num(playback.startup, digits: 1) + " s · "
            + num(playback.rate, digits: 2) + "x"

        let network = label("Network")
            + "down " + String(sample.netCaddyBytes) + " B · cdn "
            + String(sample.netCDNBytes) + " B · "
            + String(sample.netRequests) + " req"

        let session = label("Session")
            + text(sample.sessionItems) + " items · "
            + text(sample.sessionAuthors) + " authors · repeat "
            + num(sample.sessionRepeat, digits: 2)

        return Lines(
            feed: feed,
            video: video,
            detail: detail,
            playback: playbackText,
            network: network,
            session: session
        )
    }

    private static func label(_ name: String) -> String {
        name.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
    }

    private static func text(_ value: Int?) -> String {
        guard let value = value else { return "-" }
        return String(value)
    }

    private static func num(_ value: Double?, digits: Int) -> String {
        guard let value = value, value.isFinite else { return "-" }
        return String(format: "%.\(digits)f", value)
    }

    private static func kbps(_ bitsPerSecond: Double?) -> String {
        guard let value = bitsPerSecond, value.isFinite, value > 0 else { return "-" }
        let scaled = (value / 1000).rounded()
        guard scaled.isFinite, scaled > 0, scaled < Double(Int.max) else { return "-" }
        return String(Int(scaled))
    }

    // MARK: - 线程

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}

/// 供 URLSession 使用的采集钩子：把 didFinishCollecting 的 metrics 交给 StatsModel。
final class StatsNetworkDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = StatsNetworkDelegate()

    private let model: StatsModel

    init(model: StatsModel = StatsModel.shared) {
        self.model = model
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        model.recordNetwork(metrics: metrics)
    }
}
