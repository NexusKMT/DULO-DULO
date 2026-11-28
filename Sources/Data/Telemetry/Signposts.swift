import Foundation

#if canImport(os)
import os
#endif

#if canImport(QuartzCore)
import QuartzCore
#endif

/// Instruments intervals for the three phases of a playback.
///
/// `docs/TELEMETRY.md` §2: the interval is what Instruments draws and the record
/// is what the sink keeps — both come from the same measurement, so a profile and
/// a JSON line can be read side by side. `OSSignposter` is inert until a trace is
/// recording, so the hot path pays nothing in production.
///
/// The API exists on every platform; without the `os` module (the Linux build
/// loop) the spans degrade to plain timers.
enum Signposts {
    static let subsystem = "dev.dulo.player"

    enum Phase {
        case manifest
        case resolve
        case firstFrame
        case stall

        #if canImport(os)
        var name: StaticString {
            switch self {
            case .manifest: return "manifest_fetch"
            case .resolve: return "resolve"
            case .firstFrame: return "first_frame"
            case .stall: return "stall"
            }
        }

        var poster: OSSignposter {
            switch self {
            case .manifest: return Signposts.manifestPoster
            case .resolve: return Signposts.resolverPoster
            case .firstFrame, .stall: return Signposts.playerPoster
            }
        }
        #endif
    }

    /// A running interval. Ending it returns the wall time it covered, so the
    /// record and the signpost can never disagree.
    struct Span {
        let phase: Phase
        let startedAt: Double
        #if canImport(os)
        let state: OSSignpostIntervalState
        #endif

        var elapsedMs: Double {
            max(0, (Signposts.now() - startedAt) * 1000)
        }
    }

    #if canImport(os)
    private static let manifestPoster = OSSignposter(subsystem: subsystem, category: "manifest")
    private static let resolverPoster = OSSignposter(subsystem: subsystem, category: "resolver")
    private static let playerPoster = OSSignposter(subsystem: subsystem, category: "player")
    #endif

    // MARK: Phases

    static func beginManifestFetch() -> Span { begin(.manifest) }
    static func endManifestFetch(_ span: Span) { end(span) }

    static func beginResolve() -> Span { begin(.resolve) }
    static func endResolve(_ span: Span) { end(span) }

    static func beginFirstFrame() -> Span { begin(.firstFrame) }
    static func endFirstFrame(_ span: Span) { end(span) }

    static func beginStall() -> Span { begin(.stall) }
    static func endStall(_ span: Span) { end(span) }

    // MARK: Points in time

    enum Event {
        /// `304` from the static origin: the cached manifest was reused.
        case manifestNotModified
    }

    static func emit(_ event: Event) {
        #if canImport(os)
        switch event {
        case .manifestNotModified:
            manifestPoster.emitEvent(
                "manifest_not_modified",
                id: manifestPoster.makeSignpostID()
            )
        }
        #endif
    }

    // MARK: Plumbing

    private static func begin(_ phase: Phase) -> Span {
        #if canImport(os)
        let poster = phase.poster
        return Span(
            phase: phase,
            startedAt: now(),
            state: poster.beginInterval(phase.name, id: poster.makeSignpostID())
        )
        #else
        return Span(phase: phase, startedAt: now())
        #endif
    }

    private static func end(_ span: Span) {
        #if canImport(os)
        _ = span.phase.poster.endInterval(span.phase.name, span.state)
        #endif
    }

    /// Monotonic clock, the same one `AVTelemetryTracker` measures TTFF with.
    static func now() -> Double {
        #if canImport(QuartzCore)
        return CACurrentMediaTime()
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }
}
