// 跨文件/不确定的符号（按 iOS 15 保守形式使用）：
// - StatsModel（Sources/Features/Diagnostics/StatsModel.swift）是诊断面板的接收端：解析成功后调用
//   recordFeed(byteCount:itemCount:statusCode:fetchMilliseconds:parseMilliseconds:)，
//   任务级 delegate 调用 recordNetwork(metrics:)。两处都用 #if os(iOS) 包住，
//   因为 SwiftPM 的 macOS DuloCore target 不含 Diagnostics 文件。
// - URLSessionTaskMetrics / URLSessionTaskTransactionMetrics 与 countOfResponseBodyBytesReceived（Int64），
//   按 iOS 13+ 声明使用。
// - URLSession.data(for:delegate:)（iOS 15）。

import Foundation

enum AppSettings {
    static let assetsBaseUrl = "http://192.168.2.3:8082"
}

struct MediaException: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

struct MediaClient {
    static let shared = MediaClient()

    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(
            memoryCapacity: 16 << 20,
            diskCapacity: 256 << 20,
            directory: nil
        )
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        self.session = URLSession(configuration: configuration)
    }

    func loadFeed(baseUrl: String, forceReload: Bool = false) async throws -> [VideoItem] {
        let url = try Self.feedURL(baseUrl: baseUrl)
        var request = URLRequest(
            url: url,
            cachePolicy: forceReload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy,
            timeoutInterval: 15
        )
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "accept")

        let collector = FeedMetricsCollector()
        let fetchStart = ProcessInfo.processInfo.systemUptime
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: collector)
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaException("目录请求失败: \(error.localizedDescription)")
        }
        let fetchMilliseconds = (ProcessInfo.processInfo.systemUptime - fetchStart) * 1000

        guard let http = response as? HTTPURLResponse else {
            throw MediaException("目录响应无效")
        }
        let notModified = http.statusCode == 304
        var payload = data
        if notModified {
            guard let cached = session.configuration.urlCache?.cachedResponse(for: request) else {
                throw MediaException("目录未修改但缺少本地缓存")
            }
            payload = cached.data
        } else if http.statusCode < 200 || http.statusCode >= 300 {
            throw MediaException("目录不可用: HTTP \(http.statusCode)")
        }

        if collector.metrics == nil {
            await Task.yield()
        }
        var transaction: URLSessionTaskTransactionMetrics?
        if let collected = collector.metrics {
            transaction = collected.transactionMetrics.last
        }
        let bodyBytes: Int
        if let transaction = transaction, transaction.countOfResponseBodyBytesReceived > 0 {
            bodyBytes = Int(transaction.countOfResponseBodyBytesReceived)
        } else {
            bodyBytes = payload.count
        }

        // 面板的 Feed 行只表达「304/200」：本地缓存命中与真正的 304 都记 304，其余记真实状态码。
        let fromCache = notModified
            || transaction?.resourceFetchType == URLSessionTaskMetrics.ResourceFetchType.localCache
        let reportedStatus = fromCache ? 304 : http.statusCode

        let parseStart = ProcessInfo.processInfo.systemUptime
        let items = try Self.decodeFeed(payload)
        let parseMilliseconds = (ProcessInfo.processInfo.systemUptime - parseStart) * 1000

        Self.reportFeed(
            bodyBytes: bodyBytes,
            itemCount: items.count,
            statusCode: reportedStatus,
            fetchMilliseconds: fetchMilliseconds,
            parseMilliseconds: parseMilliseconds
        )
        return items
    }

    private static func feedURL(baseUrl: String) throws -> URL {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MediaException("目录地址为空")
        }
        guard let base = URL(string: trimmed) else {
            throw MediaException("目录地址无效")
        }
        return base.appendingPathComponent("feed.json")
    }

    private static func decodeFeed(_ data: Data) throws -> [VideoItem] {
        guard !data.isEmpty else {
            throw MediaException("目录内容为空")
        }
        let decoder = JSONDecoder()
        let leading = data.first(where: { byte in
            byte != 0x20 && byte != 0x0A && byte != 0x0D && byte != 0x09
                && byte != 0xEF && byte != 0xBB && byte != 0xBF
        })
        var isArray = false
        if let first = leading, first == 0x5B {
            isArray = true
        }
        if isArray {
            do {
                return try decoder.decode([VideoItem].self, from: data)
            } catch {
                throw MediaException("目录解析失败")
            }
        }
        do {
            return try decoder.decode(FeedEnvelope.self, from: data).items
        } catch {
            if let items = try? decoder.decode([VideoItem].self, from: data) {
                return items
            }
            throw MediaException("目录解析失败")
        }
    }

    private static func reportFeed(
        bodyBytes: Int,
        itemCount: Int,
        statusCode: Int,
        fetchMilliseconds: Double,
        parseMilliseconds: Double
    ) {
        #if os(iOS)
        StatsModel.shared.recordFeed(
            byteCount: bodyBytes,
            itemCount: itemCount,
            statusCode: statusCode,
            fetchMilliseconds: fetchMilliseconds,
            parseMilliseconds: parseMilliseconds
        )
        #endif
    }
}

private struct FeedEnvelope: Decodable {
    let items: [VideoItem]
}

private final class FeedMetricsCollector: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var storedMetrics: URLSessionTaskMetrics?

    var metrics: URLSessionTaskMetrics? {
        lock.lock()
        defer { lock.unlock() }
        return storedMetrics
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        lock.lock()
        storedMetrics = metrics
        lock.unlock()
        #if os(iOS)
        StatsModel.shared.recordNetwork(metrics: metrics)
        #endif
    }
}
