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
        let task: Task<MediaResolution, Never>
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
        let start = Int.random(in: 0..<index.shards.count)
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
    func resolveMedia(id: String, force: Bool = false) async -> MediaResolution {
        if let pending = inFlight[id], !force {
            return await pending.task.value
        }
        let requestId = nextRequestId
        nextRequestId += 1
        let task = Task<MediaResolution, Never> {
            do {
                let content = try await DouyinClient.shared.content(for: id)
                return .ready(Self.media(from: content, id: id))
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

    private static func media(from content: MediaContent, id: String) -> ResolvedMedia {
        switch content {
        case .video(let url):
            return .video(url: url.absoluteString)
        case .images(let slides, let music):
            return .images(
                music: music?.absoluteString,
                slides: slides.enumerated().map { index, slide in
                    GallerySlide(
                        id: "\(id)_\(index)",
                        imageUrl: slide.imageUrl.absoluteString,
                        motionVideoUrl: slide.motionUrl?.absoluteString,
                        aspectRatio: slide.aspectRatio
                    )
                }
            )
        }
    }
}
