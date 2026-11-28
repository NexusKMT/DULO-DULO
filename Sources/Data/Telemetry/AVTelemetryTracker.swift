import Foundation
import AVFoundation
import Combine

#if canImport(QuartzCore)
import QuartzCore
#endif

/// Playback telemetry engine for measuring Time-to-First-Frame (TTFF),
/// AVPlayerItem access QoS logs, stall duration, and active hardware decoder concurrency.
public final class AVTelemetryTracker: ObservableObject {
    public static let shared = AVTelemetryTracker()

    public struct VideoPlaybackTelemetry: Equatable {
        public let videoId: String
        public var ttffMs: Double = 0.0
        public var cacheTier: String = "UNKNOWN"
        public var isCacheHit: Bool = false
        public var numberOfStalls: Int = 0
        public var observedBitrateKbps: Double = 0.0
        public var indicatedBitrateKbps: Double = 0.0
        public var isReadyForDisplay: Bool = false
        public var hasPlaybackFailed: Bool = false
        public var lastError: String? = nil
    }

    @Published public private(set) var latestTelemetry: VideoPlaybackTelemetry?
    @Published public private(set) var activeDecoderCount: Int = 0

    private var trackingSessions: [String: SessionState] = [:]
    /// Only what the error log needs: which session owns the item, and where
    /// the bytes were supposed to come from.
    private var itemObservers: [ObjectIdentifier: ItemBinding] = [:]
    private struct ItemBinding {
        let videoId: String
        let host: Telemetry.RenditionHost
    }
    private let lock = NSLock()

    private struct SessionState {
        let triggerTime: CFTimeInterval
        let trigger: Telemetry.FirstFrameTrigger
        let cacheTier: String
        let isCacheHit: Bool
        /// Set by `AVPlayerItemPlaybackStalled`, cleared by the next access-log
        /// entry: that pair is the only honest end-to-end stall interval the app
        /// can measure.
        var stallStartedAt: CFTimeInterval?
        var telemetry: VideoPlaybackTelemetry
    }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessLogEntry(_:)),
            name: .AVPlayerItemNewAccessLogEntry,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleErrorLogEntry(_:)),
            name: .AVPlayerItemNewErrorLogEntry,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handlePlaybackStalled(_:)),
            name: .AVPlayerItemPlaybackStalled,
            object: nil
        )
    }

    // MARK: - Hardware Decoder Tracker (Apple A9 hardware budget: strictly max 2 concurrent in feed)

    public func registerActiveDecoder() {
        lock.lock()
        activeDecoderCount += 1
        lock.unlock()
    }

    public func unregisterActiveDecoder() {
        lock.lock()
        activeDecoderCount = max(0, activeDecoderCount - 1)
        lock.unlock()
    }

    // MARK: - TTFF Instrumentation

    /// Invoked the exact microsecond the user swipes or transitions to a streamId / video.
    /// A real page change starts a new TTFF measurement.
    public func recordSwipeTrigger(for videoId: String, cacheTier: String, isCacheHit: Bool) {
        lock.lock()
        beginSessionLocked(for: videoId, trigger: .swipe, cacheTier: cacheTier, isCacheHit: isCacheHit)
        lock.unlock()
    }

    /// Invoked when the pager settles. This must not reset a session that was
    /// already started by `scrollViewWillEndDragging`; doing so produced two
    /// `video_startup_trace` events for one video and biased TTFF downward.
    public func recordPageSettled(for videoId: String, cacheTier: String, isCacheHit: Bool) {
        lock.lock()
        if trackingSessions[videoId] == nil {
            beginSessionLocked(for: videoId, trigger: .settle, cacheTier: cacheTier, isCacheHit: isCacheHit)
        }
        lock.unlock()
    }

    /// Test/instrumentation hook. Returns the monotonic trigger time for a video.
    func trackingSessionStart(for videoId: String) -> CFTimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return trackingSessions[videoId]?.triggerTime
    }

    private func beginSessionLocked(
        for videoId: String,
        trigger: Telemetry.FirstFrameTrigger,
        cacheTier: String,
        isCacheHit: Bool
    ) {
        let initial = VideoPlaybackTelemetry(
            videoId: videoId,
            ttffMs: 0.0,
            cacheTier: cacheTier,
            isCacheHit: isCacheHit
        )
        trackingSessions[videoId] = SessionState(
            triggerTime: CACurrentMediaTime(),
            trigger: trigger,
            cacheTier: cacheTier,
            isCacheHit: isCacheHit,
            telemetry: initial
        )
    }

    /// Binds an active AVPlayerItem to its videoId for access log event routing.
    /// `host` is the upstream host from before the local proxy rewrite; a local
    /// `127.0.0.1` asset URL says nothing about the rendition behind it.
    public func bindItem(_ item: AVPlayerItem, for videoId: String, host: String? = nil) {
        lock.lock()
        itemObservers[ObjectIdentifier(item)] = ItemBinding(
            videoId: videoId,
            host: Telemetry.RenditionHost(host: host)
        )
        lock.unlock()
    }

    public func unbindItem(_ item: AVPlayerItem) {
        lock.lock()
        itemObservers.removeValue(forKey: ObjectIdentifier(item))
        lock.unlock()
    }

    /// Invoked the exact moment `AVPlayerLayer.isReadyForDisplay` transitions to `true`.
    /// This proves hardware decoder frame 0 presentation on screen.
    public func recordReadyForDisplay(for videoId: String) {
        let now = CACurrentMediaTime()
        lock.lock()
        guard var session = trackingSessions[videoId] else {
            lock.unlock()
            return
        }

        // Idempotency guard: ignore duplicate calls across AVPlayerLooper queue cycles
        if session.telemetry.isReadyForDisplay {
            lock.unlock()
            return
        }

        let elapsedMs = (now - session.triggerTime) * 1000.0
        session.telemetry.ttffMs = elapsedMs
        session.telemetry.isReadyForDisplay = true
        trackingSessions[videoId] = session
        let updatedTelemetry = session.telemetry
        lock.unlock()

        Task { @MainActor in
            self.latestTelemetry = updatedTelemetry
        }

        // Trigger -> frame 0 on screen. No video id: §4 keeps content out of the
        // attributes and correlates through `session.id` instead.
        TelemetryClient.shared.record(Telemetry.firstFrame(
            durationMs: elapsedMs,
            cacheTier: updatedTelemetry.cacheTier,
            cacheHit: updatedTelemetry.isCacheHit,
            trigger: session.trigger
        ))
    }

    // MARK: - AVPlayerItem Access & Error Log Handlers

    @objc private func handleAccessLogEntry(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem,
              let accessLog = item.accessLog(),
              let lastEvent = accessLog.events.last else { return }

        lock.lock()
        guard let binding = itemObservers[ObjectIdentifier(item)],
              var session = trackingSessions[binding.videoId] else {
            lock.unlock()
            return
        }
        let videoId = binding.videoId

        session.telemetry.numberOfStalls = lastEvent.numberOfStalls
        session.telemetry.observedBitrateKbps = lastEvent.observedBitrate / 1000.0
        session.telemetry.indicatedBitrateKbps = lastEvent.indicatedBitrate / 1000.0
        // An access-log entry during playback means audio is flowing again, so a
        // pending stall has ended. `nil` when the stall never resumed: that is a
        // failure story, not a stall story.
        var stalledMs: Double?
        if let startedAt = session.stallStartedAt {
            stalledMs = max(0, (CACurrentMediaTime() - startedAt) * 1000)
            session.stallStartedAt = nil
        }
        trackingSessions[videoId] = session
        let snapshot = session.telemetry
        lock.unlock()

        if let stalledMs {
            TelemetryClient.shared.record(Telemetry.stall(durationMs: stalledMs))
        }

        Task { @MainActor in
            self.latestTelemetry = snapshot
        }
    }

    @objc private func handleErrorLogEntry(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem,
              let errorLog = item.errorLog(),
              let lastEvent = errorLog.events.last else { return }

        lock.lock()
        guard let binding = itemObservers[ObjectIdentifier(item)],
              var session = trackingSessions[binding.videoId] else {
            lock.unlock()
            return
        }
        // AVPlayer appends an error-log event on every retry; only the first one
        // per item is news, the rest are the same failure repeated.
        let isFirstError = !session.telemetry.hasPlaybackFailed
        session.telemetry.hasPlaybackFailed = true
        session.telemetry.lastError = "\(lastEvent.errorDomain) (\(lastEvent.errorStatusCode))"
        trackingSessions[binding.videoId] = session
        let snapshot = session.telemetry
        lock.unlock()

        if isFirstError {
            TelemetryClient.shared.record(Telemetry.playbackError(
                domain: Telemetry.PlaybackErrorDomain(raw: lastEvent.errorDomain),
                status: lastEvent.errorStatusCode,
                host: binding.host
            ))
        }

        Task { @MainActor in
            self.latestTelemetry = snapshot
        }
    }

    @objc private func handlePlaybackStalled(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem else { return }
        lock.lock()
        guard let binding = itemObservers[ObjectIdentifier(item)],
              var session = trackingSessions[binding.videoId] else {
            lock.unlock()
            return
        }
        let videoId = binding.videoId
        session.telemetry.numberOfStalls += 1
        if session.stallStartedAt == nil {
            session.stallStartedAt = CACurrentMediaTime()
        }
        trackingSessions[videoId] = session
        let snapshot = session.telemetry
        lock.unlock()

        Task { @MainActor in
            self.latestTelemetry = snapshot
        }
    }
}
