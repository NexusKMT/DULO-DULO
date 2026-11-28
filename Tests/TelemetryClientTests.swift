import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

/// Delivery policy (`docs/TELEMETRY.md` §5): batch, delete only on 2xx,
/// honour `Retry-After`, dead-letter permanent 4xx, and stop recording when the
/// user said no.
final class TelemetryClientTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("telemetry-client-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "telemetry-consent-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        if let suiteName {
            defaults.removePersistentDomain(forName: suiteName)
        }
        directory = nil
        defaults = nil
        suiteName = nil
        try super.tearDownWithError()
    }

    /// Records the bodies it was given and answers from a script.
    private actor FakeTransport: TelemetryTransport {
        private(set) var bodies: [Data] = []
        private(set) var urls: [URL] = []
        private var responses: [TelemetryHTTPResult]

        init(_ responses: [TelemetryHTTPResult]) {
            self.responses = responses
        }

        func post(_ body: Data, to url: URL) async throws -> TelemetryHTTPResult {
            bodies.append(body)
            urls.append(url)
            guard !responses.isEmpty else { return TelemetryHTTPResult(statusCode: 200) }
            return responses.removeFirst()
        }
    }

    private func makeClient(
        transport: TelemetryTransport,
        batchLimit: Int = 50,
        batchByteLimit: Int = 200_000
    ) -> TelemetryClient {
        TelemetryClient(
            store: TelemetryStore(directory: directory),
            transport: transport,
            configuration: TelemetryClient.Configuration(
                batchLimit: batchLimit,
                batchByteLimit: batchByteLimit
            ),
            defaults: defaults
        )
    }

    private func event(_ index: Int) -> TelemetryEvent {
        TelemetryEvent(
            eventName: "dulo.test",
            severity: .info,
            attributes: ["n": .int(index), "pad": .string(String(repeating: "x", count: 120))]
        )
    }

    // MARK: Success

    func testSuccessAcknowledgesAndPostsOneJSONArray() async throws {
        let transport = FakeTransport([TelemetryHTTPResult(statusCode: 200)])
        let client = makeClient(transport: transport)
        client.appendNow(event(0))
        client.appendNow(event(1))

        await client.flush()

        XCTAssertEqual(client.store.eventCount, 0)
        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count, 1)
        let object = try JSONSerialization.jsonObject(with: bodies[0])
        XCTAssertEqual((object as? [Any])?.count, 2)
        let status = client.status()
        XCTAssertEqual(status.lastStatusCode, 200)
        XCTAssertNotNil(status.lastSuccessAt)
        XCTAssertEqual(status.consecutiveFailures, 0)
    }

    func testEndpointIsBuiltFromBaseURLWithoutEncodingTheSlash() {
        let configuration = TelemetryClient.Configuration(
            baseURL: URL(string: "http://192.168.2.3:8082")!
        )
        XCTAssertEqual(
            configuration.endpointURL.absoluteString,
            "http://192.168.2.3:8082/api/telemetry"
        )
    }

    // MARK: Retry

    func testServerErrorKeepsTheRecordsAndCountsAFailure() async {
        let client = makeClient(transport: FakeTransport([TelemetryHTTPResult(statusCode: 503)]))
        client.appendNow(event(0))
        client.appendNow(event(1))

        await client.flush()

        XCTAssertEqual(client.store.eventCount, 2)
        XCTAssertEqual(client.status().consecutiveFailures, 1)
        XCTAssertEqual(client.status().lastStatusCode, 503)
    }

    func testPermanentRejectionDeadLettersInsteadOfWedgeing() async {
        let client = makeClient(transport: FakeTransport([TelemetryHTTPResult(statusCode: 413)]))
        client.appendNow(event(0))

        await client.flush()

        XCTAssertEqual(client.store.eventCount, 0)
        XCTAssertEqual(client.status().droppedBatches, 1)
    }

    func testBatchByteBudgetSendsOnlyWhatFits() async {
        let transport = FakeTransport([TelemetryHTTPResult(statusCode: 200)])
        let client = makeClient(transport: transport, batchLimit: 50, batchByteLimit: 200)
        client.appendNow(event(0))
        client.appendNow(event(1))
        client.appendNow(event(2))

        await client.flush()

        let bodies = await transport.bodies
        XCTAssertEqual(bodies.count, 1)
        let batch = (try? JSONSerialization.jsonObject(with: bodies[0])) as? [Any]
        XCTAssertEqual(batch?.count, 1)
        XCTAssertEqual(client.store.eventCount, 2)
    }

    func testRetryAfterHeaderIsParsedAsSecondsOrDate() throws {
        let url = URL(string: "http://192.168.2.3:8082")!
        let seconds = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 429,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": "7"]
        ))
        XCTAssertEqual(URLSessionTelemetryTransport.retryAfter(from: seconds), 7)

        let future = Date().addingTimeInterval(120)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let dated = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 503,
            httpVersion: "HTTP/1.1",
            headerFields: ["Retry-After": formatter.string(from: future)]
        ))
        let delay = try XCTUnwrap(URLSessionTelemetryTransport.retryAfter(from: dated))
        XCTAssertEqual(delay, 120, accuracy: 2)
    }

    func testBackoffIsJitteredWithinTheCap() {
        let policy = TelemetryRetryPolicy(baseDelay: 2, multiplier: 2, maxDelay: 300)
        XCTAssertEqual(policy.delay(forAttempt: 0), 0)
        XCTAssertEqual(policy.delay(forAttempt: 3, random: 0), 0)
        XCTAssertEqual(policy.delay(forAttempt: 3, random: 1), 8)
        // Full jitter: every value stays inside the exponential cap.
        XCTAssertLessThanOrEqual(policy.delay(forAttempt: 20, random: 1), 300)
    }

    // MARK: Consent

    func testDisabledConsentDropsEventsBeforeTheyReachTheDisk() {
        let client = makeClient(transport: FakeTransport([]))
        client.isEnabled = false

        XCTAssertFalse(client.appendNow(event(0)))
        XCTAssertEqual(client.store.eventCount, 0)
        XCTAssertFalse(client.status().isEnabled)
    }
}
