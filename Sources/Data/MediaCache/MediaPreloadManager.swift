import Foundation

/// Industrial-grade, zero-player pre-buffering manager (ByteDance TTVideoEngine & KTVHTTPCache benchmark).
/// Pre-downloads upcoming videos (N+1) and Live Photo motion loops directly to disk with moov-aware adaptive expansion.
/// Consumes 0 hardware decoders and negligible RAM, enabling true 0ms first-frame instant startup.
public final class MediaPreloadManager: NSObject, URLSessionDataDelegate {
    public static let shared = MediaPreloadManager()

    public static let videoPreloadSize: Int64 = 800 * 1024 // Conservative floor until the sample table says otherwise.
    public static let livePhotoPreloadSize: Int64 = 400 * 1024 // 400 KB (Live Photo loop)
    public static let maxAdaptivePreloadSize: Int64 = 8 * 1024 * 1024 // 8 MB ceiling for a single item's preload
    /// Budget expressed as a duration, matching Media3's
    /// `PreloadConfiguration(targetPreloadDurationUs:)`. The byte range for it is
    /// read from the sample table instead of being guessed.
    public static let preloadSeconds: Double = 5

    private struct TaskContext {
        let key: String
        /// Which rendition the warmed bytes belong to, stamped on every chunk so a
        /// later resolve to a different encode cannot resume this file.
        let rendition: String?
        var targetSize: Int64
        var currentOffset: Int64
        var totalLength: Int64
        var contentType: String
        /// Walks box headers as bytes arrive, so a `moov` behind a large
        /// `free`/`skip` box is still found (a fixed 1KB probe was not enough).
        var scanner: MP4BoxScanner
        /// `moov` bounds once the scanner found them (-1 = not yet).
        var moovStart: Int64 = -1
        var moovEnd: Int64 = -1
        /// Index bytes collected across chunks, so the sample table can be read.
        var moovBuffer = Data()
        var didBudget = false
        /// Last bytes of the previous chunk: a `moov` header can straddle two.
        var previousChunkTail = Data()
    }

    private let storage: MediaCacheStorage
    private let lock = NSLock()
    private var activeTasks: [String: URLSessionDataTask] = [:]
    private var taskContexts: [Int: TaskContext] = [:] // taskIdentifier -> TaskContext

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public init(storage: MediaCacheStorage = .shared) {
        self.storage = storage
        super.init()
    }

    /// `moov` end for a header prefix, kept for callers holding only a prefix.
    /// The preload path itself uses `MP4BoxScanner` incrementally.
    public static func parseMoovBoundary(in data: Data) -> Int64? {
        MP4BoxScanner.moovEnd(in: data)
    }

    /// Preloads up to `targetSize` bytes (default 800KB) of the specified video/motion URL directly to disk.
    /// Dynamically expands targetSize if the MP4 moov atom exceeds the initial budget.
    public func preload(url: URL, key: String? = nil, targetSize: Int64 = videoPreloadSize) {
        let cacheKey = MediaCacheKey.compute(url: url, hint: key)

        // 1. If already cached at least targetSize or completely cached, skip!
        if let meta = storage.metadata(for: cacheKey), meta.cachedBytes >= targetSize || meta.isComplete {
            return
        }

        lock.lock()
        // If already actively downloading this key, do not duplicate
        if activeTasks[cacheKey] != nil {
            lock.unlock()
            return
        }
        lock.unlock()

        // Send Range header with room for dynamic moov expansion up to maxAdaptivePreloadSize
        let requestCeiling = max(targetSize, Self.maxAdaptivePreloadSize)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(MediaNetworkHeaders.douyinUA, forHTTPHeaderField: "User-Agent")
        request.setValue(MediaNetworkHeaders.douyinReferer, forHTTPHeaderField: "Referer")
        request.setValue("bytes=0-\(requestCeiling - 1)", forHTTPHeaderField: "Range")

        let task = session.dataTask(with: request)
        let taskId = task.taskIdentifier

        lock.lock()
        activeTasks[cacheKey] = task
        taskContexts[taskId] = TaskContext(
            key: cacheKey,
            rendition: MediaCacheKey.rendition(of: url),
            targetSize: targetSize,
            currentOffset: 0,
            totalLength: 0,
            contentType: "video/mp4",
            scanner: MP4BoxScanner()
        )
        lock.unlock()

        task.resume()
    }

    // MARK: - URLSessionDataDelegate (Streaming Chunks Directly to Disk)

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200 || http.statusCode == 206 else {
            completionHandler(.cancel)
            return
        }

        var totalLen: Int64 = 0
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = cr.lastIndex(of: "/") {
            let totalStr = cr[cr.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
            totalLen = Int64(totalStr) ?? 0
        }
        if totalLen == 0, let cl = http.value(forHTTPHeaderField: "Content-Length") {
            totalLen = Int64(cl) ?? 0
        }

        let type = http.value(forHTTPHeaderField: "Content-Type") ?? "video/mp4"

        lock.lock()
        if var ctx = taskContexts[dataTask.taskIdentifier] {
            ctx.totalLength = totalLen
            ctx.contentType = type
            taskContexts[dataTask.taskIdentifier] = ctx
        }
        lock.unlock()

        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }

        lock.lock()
        guard var ctx = taskContexts[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }
        let writeOffset = ctx.currentOffset
        ctx.currentOffset += Int64(data.count)
        let key = ctx.key
        let totalLen = ctx.totalLength
        let cType = ctx.contentType
        let rendition = ctx.rendition

        // Locate `moov`, then let its sample table — not a constant — decide how
        // many bytes the first `preloadSeconds` need (ISO/IEC 14496-12 stbl).
        switch ctx.scanner.consume(data, chunkOffset: writeOffset) {
        case .moov(let start, let end):
            ctx.moovStart = start
            ctx.moovEnd = end
        case .mdatBeforeMoov:
            // Index at EOF: a prefix cannot budget this one. Head bytes are still
            // worth keeping, and the tail is served by the proxy's suffix path.
            break
        case .needMore, .invalid:
            break
        }
        Self.captureIndex(into: &ctx, chunk: data, chunkOffset: writeOffset)
        // Keep the tail for the next call: a 64-bit box header can straddle chunks.
        ctx.previousChunkTail = data.suffix(16)

        let reachedLimit = ctx.currentOffset >= ctx.targetSize
        taskContexts[dataTask.taskIdentifier] = ctx
        lock.unlock()

        // Append chunk directly to disk storage
        storage.writeData(
            for: key,
            data: data,
            offset: writeOffset,
            contentLength: totalLen,
            contentType: cType,
            rendition: rendition
        )

        // If target size reached, gracefully stop!
        if reachedLimit {
            dataTask.cancel()
            cleanupTask(dataTask.taskIdentifier, key: key)
            storage.flushMetadata(for: key)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let key = taskContexts[task.taskIdentifier]?.key
        lock.unlock()
        if let key = key {
            cleanupTask(task.taskIdentifier, key: key)
            storage.flushMetadata(for: key)
        }
    }

    /// Collects the `moov` box across chunks and, once complete, converts the
    /// duration budget into a byte budget.
    private static func captureIndex(into ctx: inout TaskContext, chunk: Data, chunkOffset: Int64) {
        guard ctx.moovStart >= 0, ctx.moovEnd > ctx.moovStart, !ctx.didBudget else { return }
        // A 20MB index is not worth 20MB of RAM on an A9; preload keeps its floor.
        guard ctx.moovEnd - ctx.moovStart <= Self.maxAdaptivePreloadSize else {
            ctx.didBudget = true
            return
        }

        // A header that straddled the previous chunk means the box started before
        // this one; take the missing bytes from the tail we kept.
        if ctx.moovStart < chunkOffset {
            let tailOffset = chunkOffset - Int64(ctx.previousChunkTail.count)
            if ctx.moovStart >= tailOffset {
                let skip = Int(ctx.moovStart - tailOffset)
                ctx.moovBuffer.append(ctx.previousChunkTail.suffix(from: skip))
            }
        }

        let chunkEnd = chunkOffset + Int64(chunk.count)
        let lower = max(ctx.moovStart, chunkOffset)
        let upper = min(ctx.moovEnd, chunkEnd)
        if lower < upper {
            let from = Int(lower - chunkOffset)
            let to = Int(upper - chunkOffset)
            ctx.moovBuffer.append(chunk.subdata(in: from..<to))
        }

        guard Int64(ctx.moovBuffer.count) >= ctx.moovEnd - ctx.moovStart else { return }
        ctx.didBudget = true
        if let extent = MP4SampleTable.firstSecondsExtent(
            moov: ctx.moovBuffer,
            moovStart: ctx.moovStart,
            seconds: Self.preloadSeconds
        ) {
            ctx.targetSize = min(
                max(ctx.targetSize, extent.extent),
                Self.maxAdaptivePreloadSize
            )
        }
        ctx.moovBuffer.removeAll()
    }

    private func cleanupTask(_ taskId: Int, key: String) {
        lock.lock()
        defer { lock.unlock() }
        taskContexts.removeValue(forKey: taskId)
        if activeTasks[key]?.taskIdentifier == taskId {
            activeTasks.removeValue(forKey: key)
        }
    }

    // MARK: - Cancellation & Velocity Eviction

    public func cancel(key: String) {
        lock.lock()
        defer { lock.unlock() }
        let canonicalKey = MediaCacheKey.key(for: key)
        if let task = activeTasks.removeValue(forKey: canonicalKey) ?? activeTasks.removeValue(forKey: key) {
            task.cancel()
            taskContexts.removeValue(forKey: task.taskIdentifier)
        }
    }

    public func cancel(url: URL, key: String? = nil) {
        let cacheKey = MediaCacheKey.compute(url: url, hint: key)
        cancel(key: cacheKey)
    }

    public func cancelAllExcept(retainedKeys: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        let canonicalRetained = Set(retainedKeys.map { MediaCacheKey.key(for: $0) })
        var toRemove: [String] = []
        for (key, task) in activeTasks {
            let bareKey = key.hasPrefix("k_") ? String(key.dropFirst(2)) : key
            if !canonicalRetained.contains(key) && !retainedKeys.contains(bareKey) {
                task.cancel()
                taskContexts.removeValue(forKey: task.taskIdentifier)
                toRemove.append(key)
            }
        }
        for k in toRemove {
            activeTasks.removeValue(forKey: k)
        }
    }

    public func cancelAll() {
        lock.lock()
        defer { lock.unlock() }
        for task in activeTasks.values {
            task.cancel()
        }
        activeTasks.removeAll()
        taskContexts.removeAll()
    }
}
