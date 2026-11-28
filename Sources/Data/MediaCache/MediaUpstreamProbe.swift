import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One hedged race over the `line` variants of a signed media URL, and the memory
/// of which edge won.
///
/// The probe is deliberately separate from the proxy: the player and the preloader
/// both download the same asset, and letting them race independently meant the
/// preloader could warm 800KB from the same slow edge the proxy was about to avoid.
final class MediaUpstreamProbe: NSObject, URLSessionDataDelegate {
    struct Winner {
        let url: URL
        let response: HTTPURLResponse
        let latencyMs: Double
    }

    /// Races every candidate and returns the first edge to answer.
    /// `candidates` is the original URL first, then the other lines.
    static func race(candidates: [URL], timeout: TimeInterval = 8) -> Winner? {
        guard !candidates.isEmpty else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        let probe = MediaUpstreamProbe(semaphore: semaphore)
        let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        for candidate in candidates {
            probe.start(candidate, on: session)
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            probe.abandon()
        }
        session.invalidateAndCancel()
        return probe.winner
    }

    private let semaphore: DispatchSemaphore
    private let lock = NSLock()
    private let startedAt = Date()
    private var urlsByTask: [Int: URL] = [:]
    private var started = 0
    private var finished = 0
    private var didSignal = false
    private(set) var winner: Winner?

    private init(semaphore: DispatchSemaphore) {
        self.semaphore = semaphore
    }

    /// Every candidate starts immediately: staggering only re-introduces the wait
    /// this exists to remove.
    private func start(_ url: URL, on session: URLSession) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(MediaNetworkHeaders.douyinUA, forHTTPHeaderField: "User-Agent")
        request.setValue(MediaNetworkHeaders.douyinReferer, forHTTPHeaderField: "Referer")
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        lock.lock()
        urlsByTask[task.taskIdentifier] = url
        started += 1
        lock.unlock()
        task.resume()
    }

    private func abandon() {
        lock.lock()
        winner = nil
        lock.unlock()
        signal()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(.cancel)
        lock.lock()
        if winner == nil,
           let url = urlsByTask[dataTask.taskIdentifier],
           let http = response as? HTTPURLResponse,
           (200...299).contains(http.statusCode) {
            winner = Winner(url: url, response: http, latencyMs: Date().timeIntervalSince(startedAt) * 1000)
            lock.unlock()
            signal()
            return
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        finished += 1
        let allDone = finished >= started
        let hasNoWinner = winner == nil
        lock.unlock()
        // A dead candidate must not end the race while a live one is still out;
        // an all-dead race must end immediately rather than after the timeout.
        if allDone && hasNoWinner {
            signal()
        }
    }

    private func signal() {
        lock.lock()
        defer { lock.unlock() }
        guard !didSignal else { return }
        didSignal = true
        semaphore.signal()
    }
}

/// Remembers the winning edge per *signed* URL.
///
/// Signed URLs expire, and an expired winner would answer 403 forever, so the
/// memory is keyed by the exact signed string rather than by `aweme_id`; a fresh
/// signature simply misses and races again.
final class MediaUpstreamChoiceStore {
    static let shared = MediaUpstreamChoiceStore()

    private let lock = NSLock()
    private var edges: [String: URL] = [:]
    private var reported = Set<String>()
    private var order: [String] = []
    private let capacity = 256

    func edge(for signed: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return edges[signed]
    }

    func remember(_ edge: URL, for signed: String) {
        lock.lock()
        defer { lock.unlock() }
        edges[signed] = edge
        order.append(signed)
        if order.count > capacity {
            let evicted = order.removeFirst()
            edges.removeValue(forKey: evicted)
            reported.remove(evicted)
        }
    }

    /// True the first time a race result is seen for this signature, so a video
    /// streamed in ten ranges still reports one `dulo.upstream.choice`.
    func takeReportSlot(for signed: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if reported.contains(signed) { return false }
        reported.insert(signed)
        return true
    }

    /// Races the URL's lines (once per signature), remembers the winner, and
    /// reports it the first time this signature is seen.
    @discardableResult
    static func probeAndRemember(url: URL) -> MediaUpstreamProbe.Winner? {
        let signed = url.absoluteString
        guard let winner = MediaUpstreamProbe.race(candidates: MediaUpstreamResolver.candidates(for: url)) else {
            return nil
        }
        shared.remember(winner.url, for: signed)
        if shared.takeReportSlot(for: signed) {
            TelemetryClient.shared.record(Telemetry.upstreamChoice(
                line: MediaUpstreamResolver.line(of: winner.url),
                winner: winner.url == url ? .primary : .variant,
                ttfbMs: winner.latencyMs
            ))
        }
        return winner
    }

    /// The edge to use for this signature, racing the lines when it is unknown.
    static func edge(for url: URL) -> URL {
        if let known = shared.edge(for: url.absoluteString) { return known }
        return probeAndRemember(url: url)?.url ?? url
    }

}
