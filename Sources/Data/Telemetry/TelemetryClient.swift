import Foundation

#if canImport(UIKit)
import UIKit
#endif

// MARK: - Transport

/// What the sink answered.
struct TelemetryHTTPResult: Equatable {
    let statusCode: Int
    let retryAfter: TimeInterval?

    init(statusCode: Int, retryAfter: TimeInterval? = nil) {
        self.statusCode = statusCode
        self.retryAfter = retryAfter
    }
}

/// The one seam between the client and the network, so batching, backoff and
/// delete-on-2xx are testable without a socket.
protocol TelemetryTransport {
    func post(_ body: Data, to url: URL) async throws -> TelemetryHTTPResult
}

enum TelemetryTransportError: Error {
    case invalidResponse
}

/// Ephemeral session aimed at the static origin: no cookies, no `URLCache`, one
/// connection. The WAL is the buffer, not the URL cache.
struct URLSessionTelemetryTransport: TelemetryTransport {
    private let session: URLSession

    init(session: URLSession = URLSessionTelemetryTransport.makeSession()) {
        self.session = session
    }

    func post(_ body: Data, to url: URL) async throws -> TelemetryHTTPResult {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw TelemetryTransportError.invalidResponse
        }
        return TelemetryHTTPResult(
            statusCode: http.statusCode,
            retryAfter: Self.retryAfter(from: http)
        )
    }

    /// `Retry-After` may be seconds or an HTTP date; both mean "not yet".
    static func retryAfter(from response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespaces)) {
            return max(0, seconds)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }
}

// MARK: - Retry policy

struct TelemetryRetryPolicy: Equatable {
    var baseDelay: TimeInterval = 2
    var multiplier: Double = 2
    var maxDelay: TimeInterval = 300

    /// Exponential cap with **full jitter**: uniform in `0...cap`. Devices that
    /// lost the same Wi-Fi come back together, so a fixed schedule would rebuild
    /// the thundering herd the backoff exists to prevent.
    func delay(forAttempt attempt: Int, random: Double = Double.random(in: 0...1)) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        let exponent = Double(min(attempt - 1, 16))
        let cap = min(maxDelay, baseDelay * pow(multiplier, exponent))
        return max(0, min(1, random)) * cap
    }
}

// MARK: - Status

/// Everything the diagnostics panel shows. A value type, read on demand, so the
/// core stays free of `Combine` and remains testable off-device.
struct TelemetryStatus: Equatable {
    var isEnabled: Bool = true
    var spooledEvents: Int = 0
    var spooledBytes: Int = 0
    var consecutiveFailures: Int = 0
    var droppedBatches: Int = 0
    var lastStatusCode: Int?
    var lastError: String?
    var lastSuccessAt: Date?
    var isRunning: Bool = false
}

// MARK: - Client

/// Records events into the WAL and drains them into `POST /api/telemetry`.
///
/// * `record` never waits for the network and never touches the main thread:
///   encode + framed append on a utility queue.
/// * Delete only on 2xx. 408/429/5xx and transport errors keep the record and
///   retry with jittered backoff, honouring `Retry-After`.
/// * Permanent 4xx (400/413/415/422) will never be accepted, so those bytes go
///   to the dead-letter counter instead of wedging the queue.
/// * Paused in the background: the network is the OS's resource to reclaim.
final class TelemetryClient {
    struct Configuration: Equatable {
        var baseURL: URL = URL(string: AppSettings.assetsBaseUrl)!
        var endpointPath: String = "api/telemetry"
        var batchLimit: Int = 50
        /// `docs/TELEMETRY.md` §5: 200KB, leaving room under Caddy's 256KB cap.
        var batchByteLimit: Int = 200_000
        var retry: TelemetryRetryPolicy = TelemetryRetryPolicy()
        /// Coalescing window. Events arrive at ~2s intervals while the feed is
        /// scrolling, so a 3s debounce produced one POST per event; 10s keeps a
        /// batch at several records without delaying a real session's upload.
        var submitDelay: TimeInterval = 10
        var drainDelay: TimeInterval = 1
        var consentKey: String = "dev.dulo.telemetry.consent"

        var endpointURL: URL {
            endpointPath
                .split(separator: "/")
                .reduce(baseURL) { url, component in
                    url.appendingPathComponent(String(component))
                }
        }
    }

    static let shared = TelemetryClient()

    let store: TelemetryStore
    let configuration: Configuration

    private let transport: TelemetryTransport
    private let defaults: UserDefaults

    private let stateQueue = DispatchQueue(label: "dev.dulo.telemetry.client", qos: .utility)
    private let lock = NSLock()

    private var attempt = 0
    private var isFlushing = false
    private var isPaused = false
    private var isStarted = false
    private var timer: DispatchSourceTimer?
    private var droppedBatches = 0
    private var lastStatusCode: Int?
    private var lastError: String?
    private var lastSuccessAt: Date?
    private var observers: [NSObjectProtocol] = []

    init(
        store: TelemetryStore = .applicationSupport(),
        transport: TelemetryTransport = URLSessionTelemetryTransport(),
        configuration: Configuration = Configuration(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.transport = transport
        self.configuration = configuration
        self.defaults = defaults
    }

    // MARK: Consent

    /// §4: when this is off, locally produced events are dropped on the floor.
    /// MetricKit is collected by the OS regardless and says so in the UI.
    var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.object(forKey: configuration.consentKey) as? Bool ?? true
        }
        set {
            lock.lock()
            defaults.set(newValue, forKey: configuration.consentKey)
            lock.unlock()
            if newValue { scheduleFlush(after: 0) }
        }
    }

    // MARK: Lifecycle

    /// Drains what the previous run could not deliver; harmless when the sink is
    /// unreachable. Idempotent.
    func start() {
        lock.lock()
        let alreadyStarted = isStarted
        isStarted = true
        lock.unlock()
        guard !alreadyStarted else { return }
        registerLifecycleObservers()
        scheduleFlush(after: 5)
    }

    func stop() {
        lock.lock()
        isStarted = false
        lock.unlock()
        clearTimer()
        removeLifecycleObservers()
    }

    // MARK: Producing events

    func record(_ event: TelemetryEvent) {
        guard isEnabled else { return }
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.appendNow(event)
            self.scheduleFlush(after: self.configuration.submitDelay)
        }
    }

    /// Append on the caller's thread. `record` is the production path; tests use
    /// this so a batching assertion does not race the utility queue.
    @discardableResult
    func appendNow(_ event: TelemetryEvent) -> Bool {
        guard isEnabled else { return false }
        return store.append(event)
    }

    // MARK: Draining

    /// One drain attempt. Concurrent callers return early instead of stacking
    /// requests.
    func flush() async {
        guard isEnabled else { return }
        guard beginFlush() else { return }
        defer { endFlush() }
        await hopOffMainIfNeeded()

        let batch = store.records(
            limit: configuration.batchLimit,
            maxBytes: configuration.batchByteLimit
        )
        guard !batch.isEmpty else {
            resetAttempt()
            return
        }

        let acknowledged = Set(batch.map { $0.eventID })
        do {
            let result = try await transport.post(Self.encodeBody(batch), to: configuration.endpointURL)
            recordResponse(statusCode: result.statusCode)

            if Self.isSuccess(result.statusCode) {
                store.acknowledge(eventIDs: acknowledged)
                markSuccess()
                resetAttempt()
                if store.eventCount > 0 {
                    scheduleFlush(after: configuration.drainDelay)
                }
            } else if Self.isPermanentFailure(result.statusCode) {
                // Retrying cannot help; keep the queue moving and count the loss.
                store.acknowledge(eventIDs: acknowledged)
                markPermanentFailure(statusCode: result.statusCode)
                resetAttempt()
                if store.eventCount > 0 {
                    scheduleFlush(after: configuration.drainDelay)
                }
            } else {
                noteFailure(retryAfter: result.retryAfter, error: "HTTP \(result.statusCode)")
            }
        } catch {
            noteFailure(retryAfter: nil, error: error.localizedDescription)
        }
    }

    /// One POST body: the framed payloads, byte-for-byte, as a JSON array.
    /// Re-encoding would mean decoding every event just to serialize it again.
    static func encodeBody(_ records: [TelemetryRecord]) -> Data {
        var body = Data()
        body.append(0x5B) // [
        for (index, record) in records.enumerated() {
            if index > 0 { body.append(0x2C) } // ,
            body.append(record.payload)
        }
        body.append(0x5D) // ]
        return body
    }

    static func isSuccess(_ statusCode: Int) -> Bool {
        (200...299).contains(statusCode)
    }

    /// Payload-shape rejections only. 404/408/429/5xx are retried: the sink may be
    /// down, and the request may become deliverable.
    static func isPermanentFailure(_ statusCode: Int) -> Bool {
        [400, 413, 415, 422].contains(statusCode)
    }

    // MARK: Observability

    func status() -> TelemetryStatus {
        lock.lock()
        let enabled = defaults.object(forKey: configuration.consentKey) as? Bool ?? true
        let snapshot = TelemetryStatus(
            isEnabled: enabled,
            consecutiveFailures: attempt,
            droppedBatches: droppedBatches,
            lastStatusCode: lastStatusCode,
            lastError: lastError,
            lastSuccessAt: lastSuccessAt,
            isRunning: isStarted
        )
        lock.unlock()
        return TelemetryStatus(
            isEnabled: snapshot.isEnabled,
            spooledEvents: store.eventCount,
            spooledBytes: store.byteSize,
            consecutiveFailures: snapshot.consecutiveFailures,
            droppedBatches: snapshot.droppedBatches,
            lastStatusCode: snapshot.lastStatusCode,
            lastError: snapshot.lastError,
            lastSuccessAt: snapshot.lastSuccessAt,
            isRunning: snapshot.isRunning
        )
    }

    // MARK: Pause / resume

    func pause() {
        lock.lock()
        isPaused = true
        lock.unlock()
        clearTimer()
    }

    func resume() {
        lock.lock()
        isPaused = false
        let started = isStarted
        lock.unlock()
        guard started else { return }
        scheduleFlush(after: 2)
    }

    // MARK: Scheduling

    /// One-way hop to the client's utility queue. Suspension points never migrate
    /// a task, so a single hop at the top of `flush()` keeps every file operation
    /// below off the main thread.
    private func hopOffMainIfNeeded() async {
        guard Thread.isMainThread else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stateQueue.async { continuation.resume() }
        }
    }

    private func scheduleFlush(after delay: TimeInterval) {
        lock.lock()
        guard isStarted, !isPaused, timer == nil else {
            lock.unlock()
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: stateQueue)
        timer.schedule(deadline: .now() + max(0, delay))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.clearTimer()
            Task { await self.flush() }
        }
        self.timer = timer
        lock.unlock()
        timer.resume()
    }

    private func clearTimer() {
        lock.lock()
        let pending = timer
        timer = nil
        lock.unlock()
        pending?.cancel()
    }

    private func beginFlush() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if isPaused || isFlushing { return false }
        isFlushing = true
        return true
    }

    private func endFlush() {
        lock.lock()
        isFlushing = false
        lock.unlock()
    }

    private func recordResponse(statusCode: Int) {
        lock.lock()
        defer { lock.unlock() }
        lastStatusCode = statusCode
    }

    private func markSuccess() {
        lock.lock()
        defer { lock.unlock() }
        lastSuccessAt = Date()
        lastError = nil
    }

    private func markPermanentFailure(statusCode: Int) {
        lock.lock()
        defer { lock.unlock() }
        droppedBatches += 1
        lastError = "HTTP \(statusCode)"
    }

    private func noteFailure(retryAfter: TimeInterval?, error: String) {
        lock.lock()
        attempt += 1
        lastError = error
        let delay = retryAfter ?? configuration.retry.delay(forAttempt: attempt)
        lock.unlock()
        scheduleFlush(after: delay)
    }

    private func resetAttempt() {
        lock.lock()
        attempt = 0
        lock.unlock()
    }

    // MARK: App lifecycle

    private func registerLifecycleObservers() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        let background = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.pause()
        }
        let foreground = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.resume()
        }
        lock.lock()
        observers = [background, foreground]
        lock.unlock()
        #endif
    }

    private func removeLifecycleObservers() {
        #if canImport(UIKit)
        lock.lock()
        let tokens = observers
        observers = []
        lock.unlock()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
        #endif
    }
}
