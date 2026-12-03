import Foundation
import SwiftUI

@MainActor
final class FeedViewModel: ObservableObject {
    @Published private(set) var videos: [VideoItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let client = MediaClient.shared

    private struct InFlight {
        let requestId: Int
        let task: Task<MediaLoadResult, Never>
    }

    private var inFlight: [String: InFlight] = [:]
    private var nextRequestId = 0

    init() {
        loadFeed()
    }

    func loadFeed(forceReload: Bool = false) {
        if isLoading { return }
        error = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                try await loadAll(forceReload: forceReload)
            } catch let mediaError as MediaException {
                videos = []
                self.error = mediaError.message
            } catch {
                videos = []
                self.error = "读取视频列表失败"
            }
        }
    }

    private func loadAll(forceReload: Bool) async throws {
        let items = try await client.loadFeed(
            baseUrl: AppSettings.assetsBaseUrl,
            forceReload: forceReload
        )
        guard !items.isEmpty else { throw MediaException("服务器目录中无可用视频") }
        videos = items
        #if os(iOS)
        StatsModel.shared.recordSession(
            itemCount: items.count,
            authorCount: Self.authorCount(in: items),
            repeatRatio: Self.repeatRatio(in: items)
        )
        #endif
    }

    /// `title` 是服务端拼出的「作者名: 文案」，没有文案时就是作者名本身，
    /// 所以第一个 ": " 之前的那一段就是作者。
    static func author(of item: VideoItem) -> String {
        guard let range = item.title.range(of: ": ") else { return item.title }
        return String(item.title[..<range.lowerBound])
    }

    static func authorCount(in items: [VideoItem]) -> Int {
        Set(items.map { Self.author(of: $0) }).count
    }

    /// 同一 id 在一次目录里出现两次即为重复，比例按条目计。
    static func repeatRatio(in items: [VideoItem]) -> Double? {
        guard !items.isEmpty else { return nil }
        let unique = Set(items.map(\.id)).count
        return 1 - Double(unique) / Double(items.count)
    }

    @discardableResult
    func loadMedia(id: String, force: Bool = false) async -> MediaLoadResult {
        if let pending = inFlight[id], !force {
            return await pending.task.value
        }
        let requestId = nextRequestId
        nextRequestId += 1
        let task = Task<MediaLoadResult, Never> {
            do {
                let content = try await DouyinClient.shared.content(for: id)
                return .ready(content)
            } catch let failure as DouyinClient.Failure {
                switch failure {
                case .notFound:
                    return .notFound
                case .network, .http, .malformed:
                    return .failed
                }
            } catch {
                return .failed
            }
        }
        inFlight[id] = InFlight(requestId: requestId, task: task)
        let result = await task.value
        if inFlight[id]?.requestId == requestId {
            inFlight.removeValue(forKey: id)
        }
        return result
    }
}

struct FeedStreamItem {
    let streamId: Int64
    let video: VideoItem
}

@MainActor
final class FeedStreamStore: ObservableObject {
    @Published private(set) var items: [FeedStreamItem] = []
    @Published var activeStreamId: Int64 = 0
    var prewarmStreamId: Int64?

    private let queue: ShuffledVideoQueue<SystemRandomNumberGenerator>
    private var nextStreamId: Int64 = 0

    init(videos: [VideoItem]) {
        precondition(!videos.isEmpty)
        queue = ShuffledVideoQueue(videos: videos)
        seed()
    }

    private func seed() {
        let initialBatch = 100
        for _ in 0..<initialBatch {
            items.append(FeedStreamItem(streamId: nextStreamId, video: queue.next()))
            nextStreamId += 1
        }
        if let first = items.first {
            activeStreamId = first.streamId
        }
        if items.count > 1 {
            prewarmStreamId = items[1].streamId
        }
    }

    func setPrewarm(index: Int) {
        prewarmStreamId = items.indices.contains(index) ? items[index].streamId : nil
    }

    func appendNextIfNeeded(near index: Int) {
        guard index >= items.count - 10 else { return }
        for _ in 0..<30 {
            items.append(FeedStreamItem(streamId: nextStreamId, video: queue.next()))
            nextStreamId += 1
        }
    }
}

final class ShuffledVideoQueue<Random: RandomNumberGenerator> {
    private let videos: [VideoItem]
    private var random: Random
    private var remaining: [VideoItem] = []
    private var headIndex = 0
    private var lastId: String?

    var itemsCount: Int { videos.count }

    init(videos: [VideoItem], random: Random = SystemRandomNumberGenerator()) {
        precondition(!videos.isEmpty, "an empty library cannot create a queue")
        self.videos = videos
        self.random = random
    }

    func next() -> VideoItem {
        if headIndex >= remaining.count {
            remaining = videos.shuffled(using: &random)
            headIndex = 0
            if remaining.count > 1, remaining[0].id == lastId {
                let swapIndex = Int.random(in: 1..<remaining.count, using: &random)
                remaining.swapAt(0, swapIndex)
            }
        }
        let item = remaining[headIndex]
        headIndex += 1
        lastId = item.id
        return item
    }
}
