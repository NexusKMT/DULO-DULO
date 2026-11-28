import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

/// The wire format is a contract with the sink (`docs/TELEMETRY.md` §1): these
/// tests assert on the encoded JSON, not on the Swift struct, because the JSON is
/// what a dashboard queried last month depends on.
final class TelemetryEventTests: XCTestCase {
    private func object(_ event: TelemetryEvent) throws -> [String: Any] {
        let data = try event.encodedLine()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testManifestFetchCarriesEnvelopeAttributesAndResource() throws {
        let event = Telemetry.manifestFetch(
            status: 304,
            bytes: 0,
            durationMs: 12.5,
            cacheState: .notModified
        )
        let json = try object(event)

        XCTAssertEqual(json["eventName"] as? String, "dulo.manifest.fetch")
        XCTAssertEqual(json["severityNumber"] as? Int, 9)
        XCTAssertNotNil(json["event_id"] as? String)
        XCTAssertNotNil(json["timeUnixNano"] as? String)
        XCTAssertEqual(json["timeUnixNano"] as? String, json["observedTimeUnixNano"] as? String)

        let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
        // int64 travels as a decimal string, so a reader cannot round it.
        XCTAssertEqual(attributes["http.status"] as? String, "304")
        XCTAssertEqual(attributes["cache.state"] as? String, "not_modified")
        XCTAssertEqual(attributes["bytes"] as? String, "0")
        XCTAssertEqual(attributes["duration.ms"] as? Double, 12.5)
        XCTAssertNil(attributes["failure.kind"])

        let resource = try XCTUnwrap(json["resource"] as? [String: Any])
        XCTAssertEqual(resource["service.name"] as? String, "dev.dulo.player")
        XCTAssertNotNil(resource["os.version"] as? String)

        let scope = try XCTUnwrap(json["scope"] as? [String: Any])
        XCTAssertEqual(scope["name"] as? String, "dulo.telemetry")
        XCTAssertEqual(scope["version"] as? String, "1-0-2")

        let session = try XCTUnwrap(json["session"] as? [String: Any])
        XCTAssertNotNil(session["id"] as? String)
        XCTAssertNotNil(session["launch_seq"])
    }

    func testFailureEventsUseErrorSeverityAndKeepTheKind() throws {
        let event = Telemetry.resolve(durationMs: 40, renditions: 0, failure: .notFound)
        let json = try object(event)
        XCTAssertEqual(json["eventName"] as? String, "dulo.resolve")
        XCTAssertEqual(json["severityNumber"] as? Int, 17)

        let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["failure.kind"] as? String, "not_found")
        XCTAssertEqual(attributes["transport"] as? String, "web_detail")
    }

    func testEventNamesAreStaticDuloNames() {
        let names = [
            Telemetry.sessionStart(coldStart: true).eventName,
            Telemetry.manifestFetch(status: 200, bytes: 1, durationMs: 1, cacheState: .network).eventName,
            Telemetry.resolve(durationMs: 1, renditions: 1).eventName,
            Telemetry.firstFrame(durationMs: 1, cacheTier: "L1", cacheHit: true, trigger: .swipe).eventName,
            Telemetry.stall(durationMs: 1).eventName,
            Telemetry.playbackInterrupt(reason: .audio).eventName,
            Telemetry.metricKitReport(kind: "metric", payloadJSON: "{}").eventName
        ]
        for name in names {
            XCTAssertTrue(name.hasPrefix("dulo."), "\(name) must be namespaced")
            XCTAssertFalse(name.contains(" "), "\(name) must not be a sentence")
        }
        XCTAssertEqual(Set(names).count, names.count)
    }

    /// A black page must be explainable from one event: Apple's own domain/status
    /// plus a whitelisted host, never the URL (§4).
    func testPlaybackErrorKeepsDomainStatusAndHost() throws {
        let event = Telemetry.playbackError(domain: .osStatus, status: -12881, host: .colds)
        let json = try object(event)
        XCTAssertEqual(json["eventName"] as? String, "dulo.playback.error")
        XCTAssertEqual(json["severityNumber"] as? Int, 17)

        let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["error.domain"] as? String, "NSOSStatusErrorDomain")
        XCTAssertEqual(attributes["error.status"] as? String, "-12881")
        XCTAssertEqual(attributes["rendition.host"] as? String, "colds")
    }

    func testRenditionHostAndDomainAreWhitelists() {
        XCTAssertEqual(Telemetry.RenditionHost(host: "v26-colds.douyinvod.com"), .colds)
        XCTAssertEqual(Telemetry.RenditionHost(host: "api-play.amemv.com"), .apiPlay)
        XCTAssertEqual(Telemetry.RenditionHost(host: "127.0.0.1"), .other)
        XCTAssertEqual(Telemetry.RenditionHost(host: nil), .other)
        XCTAssertEqual(Telemetry.PlaybackErrorDomain(raw: "CoreMediaErrorDomain"), .coreMedia)
        XCTAssertEqual(Telemetry.PlaybackErrorDomain(raw: "BrandNewErrorDomain"), .other)
    }

    func testStallIsAWarningAndSamplingRateIsOptional() throws {
        let plain = try object(Telemetry.stall(durationMs: 900))
        XCTAssertEqual(plain["severityNumber"] as? Int, 13)
        XCTAssertNil((plain["attributes"] as? [String: Any])?["sample_rate"])

        let sampled = try object(Telemetry.stall(durationMs: 900, sampleRate: 0.25))
        XCTAssertEqual((sampled["attributes"] as? [String: Any])?["sample_rate"] as? Double, 0.25)
    }

    func testMetricKitBodyIsCappedAndFlagged() throws {
        let payload = String(repeating: "x", count: 20_000)
        let json = try object(Telemetry.metricKitReport(kind: "diagnostic", payloadJSON: payload))
        let body = try XCTUnwrap(json["body"] as? String)
        XCTAssertEqual(body.count, 16_000)

        let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["payload.truncated"] as? Bool, true)
        XCTAssertEqual(attributes["payload.bytes"] as? String, "20000")
    }

    func testNonFiniteDurationDoesNotBreakEncoding() throws {
        let json = try object(Telemetry.manifestFetch(
            status: 200,
            bytes: 10,
            durationMs: .infinity,
            cacheState: .network
        ))
        let attributes = try XCTUnwrap(json["attributes"] as? [String: Any])
        XCTAssertEqual(attributes["duration.ms"] as? Double, 0)
    }
}
