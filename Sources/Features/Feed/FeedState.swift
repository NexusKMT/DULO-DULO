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

    var onMoreVideos: (([VideoItem]) -> Void)? {
        didSet {
            guard let onMoreVideos, !pendingShardItems.isEmpty else { return }
            let pending = pendingShardItems
            pendingShardItems = []
            onMoreVideos(pending)
        }
    }
    private var pendingShardItems: [VideoItem] = []
    private var mergedShardPaths: Set<String> = []

    init() {
        loadFeed()
    }

    func loadFeed() {
        if isLoading { return }
        error = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                try await loadShardedFeed()
            } catch let mediaError as MediaException {
                videos = []
                self.error = mediaError.message
            } catch {
                videos = []
                self.error = "读取视频列表失败"
            }
        }
    }

    private func loadShardedFeed() async throws {
        let baseUrl = AppSettings.assetsBaseUrl
        let index = try await client.loadManifestIndex(baseUrl: baseUrl)
        guard let start = index.shards.indices.randomElement() else {
            throw MediaException("分片索引为空")
        }
        let first = try await client.loadShard(index.shards[start], baseUrl: baseUrl)
        guard !first.isEmpty else { throw MediaException("服务器目录中无可用视频") }
        mergedShardPaths = [index.shards[start].p]
        videos = first

        let remaining = Array(index.shards[(start + 1)...]) + Array(index.shards[..<start])
        Task { [weak self] in
            for shard in remaining {
                guard let self else { return }
                guard let items = try? await self.client.loadShard(shard, baseUrl: baseUrl) else { continue }
                await MainActor.run {
                    guard !self.mergedShardPaths.contains(shard.p) else { return }
                    self.mergedShardPaths.insert(shard.p)
                    if let onMoreVideos = self.onMoreVideos {
                        onMoreVideos(items)
                    } else {
                        self.pendingShardItems.append(contentsOf: items)
                    }
                }
            }
        }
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

    func appendVideos(_ videos: [VideoItem]) {
        queue.append(videos)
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
    private var videos: [VideoItem]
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

    func append(_ more: [VideoItem]) {
        guard !more.isEmpty else { return }
        videos.append(contentsOf: more)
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
