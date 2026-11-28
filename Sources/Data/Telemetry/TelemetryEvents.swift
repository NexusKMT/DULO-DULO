import Foundation

/// The complete event vocabulary. Every name is a static string literal here and
/// nowhere else (§1): interpolating a video id into `eventName` is how a metric
/// backend ends up with 28k series.
enum Telemetry {
    // MARK: Vocabulary

    enum CacheState: String {
        case network
        case notModified = "not_modified"
        case disk
    }

    enum FailureKind: String {
        case timeout
        case offline
        case cancelled
        case tls
        case dns
        case http
        case decoding
        case unsupportedVersion = "unsupported_version"
        case other

        /// Classifies a thrown `URLSession`/decode error once, so the sink never
        /// has to interpret a message string.
        static func from(_ error: Error) -> FailureKind {
            guard let urlError = error as? URLError else {
                return error is DecodingError ? .decoding : .other
            }
            switch urlError.code {
            case .timedOut:
                return .timeout
            case .cancelled:
                return .cancelled
            case .notConnectedToInternet,
                 .networkConnectionLost,
                 .cannotConnectToHost,
                 .dataNotAllowed,
                 .internationalRoamingOff,
                 .callIsActive:
                return .offline
            case .cannotFindHost, .dnsLookupFailed:
                return .dns
            case .secureConnectionFailed,
                 .serverCertificateHasBadDate,
                 .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid,
                 .appTransportSecurityRequiresSecureConnection:
                return .tls
            default:
                return .other
            }
        }
    }

    /// The wire that answered a resolve. One value, deliberately: the app knows
    /// exactly one wire (the nec-fronted detail route). If a second value ever
    /// appears here, the wire changed — which is exactly what a dashboard
    /// should notice. The old server `/resolve/{id}` path and the app-feed
    /// transport are values that can never occur again.
    enum ResolveTransport: String {
        case webDetail = "web_detail"
    }

    enum ResolveFailure: String {
        case notFound = "not_found"
        case http
        case network
        case invalidResponse = "invalid_response"
        case internalFailure = "internal_failure"
        case cancelled
    }

    enum FirstFrameTrigger: String {
        case swipe
        case settle
    }

    enum StallReason: String {
        /// AVPlayer could not keep the pipeline fed.
        case buffer
    }

    enum InterruptReason: String {
        case audio
        case route
        case background
    }

    /// Where the bytes came from, as a whitelist (§4): a raw host string is a
    /// content fingerprint, a three-value enum is a dimension.
    enum RenditionHost: String {
        case colds
        case apiPlay = "api_play"
        case other

        init(host: String?) {
            guard let host = host?.lowercased() else { self = .other; return }
            if host.contains("-colds") {
                self = .colds
            } else if host.contains("api-play") {
                self = .apiPlay
            } else {
                self = .other
            }
        }
    }

    /// Which candidate answered the upstream race.
    enum UpstreamWinner: String {
        case primary
        case variant
    }

    /// `AVPlayerItemErrorLogEvent.errorDomain` is an Apple-internal string; the
    /// enum keeps the dimension small across OS versions even if the spelling
    /// drifts, and `.other` carries the fact that it drifted.
    enum PlaybackErrorDomain: String {
        case coreMedia = "CoreMediaErrorDomain"
        case osStatus = "NSOSStatusErrorDomain"
        case urlLoading = "NSURLErrorDomain"
        case avFoundation = "AVFoundationErrorDomain"
        case other

        init(raw: String) {
            self = PlaybackErrorDomain(rawValue: raw) ?? .other
        }
    }

    // MARK: Session

    static func sessionStart(coldStart: Bool) -> TelemetryEvent {
        TelemetryEvent(
            eventName: "dulo.session.start",
            severity: .info,
            attributes: [
                "cold_start": .bool(coldStart),
                "experiment.variant": .string(ExperimentVariant.current.rawValue)
            ]
        )
    }

    // MARK: Manifest

    /// `GET /manifest.json`. `cache.state` is the interesting dimension: a 304 or
    /// a disk fallback must not be read as network latency.
    static func manifestFetch(
        status: Int?,
        bytes: Int,
        durationMs: Double,
        cacheState: CacheState,
        failure: FailureKind? = nil
    ) -> TelemetryEvent {
        var attributes: [String: TelemetryAttribute] = [
            "duration.ms": .double(durationMs),
            "bytes": .int(bytes),
            "cache.state": .string(cacheState.rawValue)
        ]
        if let status { attributes["http.status"] = .int(status) }
        if let failure { attributes["failure.kind"] = .string(failure.rawValue) }
        return TelemetryEvent(
            eventName: "dulo.manifest.fetch",
            severity: failure == nil ? .info : .error,
            attributes: attributes
        )
    }

    // MARK: Resolve

    /// Turning an `aweme_id` into a playable URL. The id itself is deliberately
    /// absent (§4): it is content, and one series per video is not telemetry.
    static func resolve(
        durationMs: Double,
        renditions: Int,
        transport: ResolveTransport = .webDetail,
        status: Int? = nil,
        failure: ResolveFailure? = nil
    ) -> TelemetryEvent {
        var attributes: [String: TelemetryAttribute] = [
            "duration.ms": .double(durationMs),
            "renditions": .int(renditions),
            "transport": .string(transport.rawValue)
        ]
        if let status { attributes["http.status"] = .int(status) }
        if let failure { attributes["failure.kind"] = .string(failure.rawValue) }
        return TelemetryEvent(
            eventName: "dulo.resolve",
            severity: failure == nil ? .info : .error,
            attributes: attributes
        )
    }

    // MARK: Playback

    /// Frame 0 presented, measured from the page trigger — the same interval the
    /// `first_frame` signpost draws.
    static func firstFrame(
        durationMs: Double,
        cacheTier: String,
        cacheHit: Bool,
        trigger: FirstFrameTrigger
    ) -> TelemetryEvent {
        TelemetryEvent(
            eventName: "dulo.first_frame",
            severity: .info,
            attributes: [
                "duration.ms": .double(durationMs),
                "cache.tier": .string(cacheTier),
                "cache.hit": .bool(cacheHit),
                "trigger": .string(trigger.rawValue)
            ]
        )
    }

    /// A playback stall that the app timed end-to-end. `sample_rate` is only
    /// present when the session was sampled (§4).
    static func stall(
        durationMs: Double,
        reason: StallReason = .buffer,
        sampleRate: Double? = nil
    ) -> TelemetryEvent {
        var attributes: [String: TelemetryAttribute] = [
            "duration.ms": .double(durationMs),
            "reason": .string(reason.rawValue)
        ]
        if let sampleRate { attributes["sample_rate"] = .double(sampleRate) }
        return TelemetryEvent(
            eventName: "dulo.stall",
            severity: .warn,
            attributes: attributes
        )
    }

    static func playbackInterrupt(reason: InterruptReason) -> TelemetryEvent {
        TelemetryEvent(
            eventName: "dulo.playback.interrupt",
            severity: .info,
            attributes: ["reason": .string(reason.rawValue)]
        )
    }

    /// The one event that explains a black page: AVFoundation's own error log.
    /// `status` is the OSStatus/URLError code as-is — it is the only low-cardinality
    /// integer that tells an unsupported stream apart from a dead CDN route.
    static func playbackError(
        domain: PlaybackErrorDomain,
        status: Int,
        host: RenditionHost
    ) -> TelemetryEvent {
        TelemetryEvent(
            eventName: "dulo.playback.error",
            severity: .error,
            attributes: [
                "error.domain": .string(domain.rawValue),
                "error.status": .int(status),
                "rendition.host": .string(host.rawValue)
            ]
        )
    }

    /// The upstream race, reported once per cold video: which `line` answered
    /// first and how long it took. No URL, no id — just whether hedging worked.
    static func upstreamChoice(line: Int?, winner: UpstreamWinner, ttfbMs: Double) -> TelemetryEvent {
        var attributes: [String: TelemetryAttribute] = [
            "winner": .string(winner.rawValue),
            "ttfb.ms": .double(ttfbMs)
        ]
        if let line { attributes["line"] = .int(line) }
        return TelemetryEvent(
            eventName: "dulo.upstream.choice",
            severity: .info,
            attributes: attributes
        )
    }

    // MARK: System

    /// MetricKit payloads are OS-owned JSON: they travel verbatim in `body` and
    /// are never re-modelled field by field (§2). The attributes only say what
    /// arrived and whether it was cut.
    static func metricKitReport(kind: String, payloadJSON: String) -> TelemetryEvent {
        let payloadBytes = payloadJSON.utf8.count
        let limit = 16_000
        let truncated = payloadJSON.count > limit
        let body = truncated ? String(payloadJSON.prefix(limit)) : payloadJSON
        var attributes: [String: TelemetryAttribute] = [
            "payload.kind": .string(kind),
            "payload.bytes": .int(payloadBytes)
        ]
        if truncated { attributes["payload.truncated"] = .bool(true) }
        return TelemetryEvent(
            eventName: "dulo.metrickit.report",
            severity: .info,
            attributes: attributes,
            body: body
        )
    }
}
