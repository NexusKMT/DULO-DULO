import Foundation
import SwiftUI

/// Feed data and on-demand media leases. Port of the Android `DuloViewModel`.
/// No player lives here: every feed page owns its own AVPlayer, so switching
/// pages is a play/pause between prepared players.
@MainActor
final class FeedViewModel: ObservableObject {
    @Published private(set) var videos: [VideoItem] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?

    private let client = MediaClient.shared

    /// Main-actor access-order cache; it does not participate in SwiftUI state.
    private let resolvedMediaCache = LeaseLruCache<ResolvedMedia>()

    /// One in-flight resolve per id; a force refresh replaces a pending
    /// request. Identity is tracked by request id because Swift's `Task` is a
    /// value type with no equality.
    private struct InFlight {
        let requestId: Int
        let priority: Int
        let task: Task<MediaResolution, Never>
    }

    private var inFlight: [String: InFlight] = [:]
    private var nextRequestId = 0

    /// Later shards arrive while the user is already swiping. They grow the queue
    /// pool in place — restarting the stream to add items would jump the page.
    /// Items that land before the pager exists are held and replayed on assignment.
    var onMoreVideos: (([VideoItem]) -> Void)? {
        didSet {
            guard let onMoreVideos, !pendingShardItems.isEmpty else { return }
            let pending = pendingShardItems
            pendingShardItems = []
            onMoreVideos(pending)
        }
    }
    private var pendingShardItems: [VideoItem] = []
    /// Shards already merged, so a retry cannot append the same 200 items twice.
    private var mergedShardPaths: Set<String> = []

    init() {
        loadFeed()
    }

    /// Initial lease for a page, if one is already cached and fresh.
    func cachedLease(for id: String) -> Lease<ResolvedMedia>? {
        resolvedMediaCache[id].flatMap { $0.isFresh() ? $0 : nil }
    }

    /// Loads or retries the video feed from the configured server.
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

    /// Index + first shard are all the first screen needs; the remaining 141
    /// shards stream in behind the user and grow the queue pool in place.
    private func loadShardedFeed() async throws {
        let baseUrl = AppSettings.assetsBaseUrl
        let index = try await client.loadManifestIndex(baseUrl: baseUrl)
        let first = try await client.loadShard(index.shards[0], baseUrl: baseUrl)
        guard !first.isEmpty else { throw MediaException("服务器目录中无可用视频") }
        mergedShardPaths = [index.shards[0].p]
        videos = first

        let remaining = Array(index.shards.dropFirst())
        Task { [weak self] in
            for shard in remaining {
                guard let self, !Task.isCancelled else { return }
                guard let items = try? await self.client.loadShard(shard, baseUrl: baseUrl) else { continue }
                await MainActor.run {
                    guard !self.mergedShardPaths.contains(shard.p) else { return }
                    self.mergedShardPaths.insert(shard.p)
                    if let onMoreVideos = self.onMoreVideos {
                        onMoreVideos(items)
                    } else {
                        // The pager is still being built; keep the shard for it.
                        self.pendingShardItems.append(contentsOf: items)
                    }
                }
            }
        }
    }

    /// Returns a fresh lease for `id`, resolving or renewing it on demand.
    /// Concurrent callers share one request; `force` bypasses both the client
    /// lease and the server cache (used after a CDN 403).
    /// `priority`: 0 for VIP active playback, 1 for speculative background prewarm.
    @discardableResult
    func resolveMedia(id: String, force: Bool = false, priority: Int = 0) async -> MediaResolution {
        if !force, let cached = cachedLease(for: id) {
            return .ready(cached)
        }
        if let pending = inFlight[id], !force {
            if priority >= pending.priority {
                return await pending.task.value
            }
            // VIP Promotion: promote pending preload task by issuing a priority 0 request
        }
        let requestId = nextRequestId
        nextRequestId += 1
        let task = Task<MediaResolution, Never> {
            // The app mints its own URLs now; there is no server to ask.
            do {
                let content = try await DouyinClient.shared.content(for: id)
                // Two signed-URL families rotate on the detail wire: the
                // `tos-cn-*` family declares its lifetime as `x-expires`, the
                // `zjcdn` family signs into the path and declares nothing. With
                // no explicit expiry, lease conservatively: a URL that dies
                // mid-lease surfaces as an item failure and force-resolves.
                let expiresAt = content.expiresAt ?? Date().addingTimeInterval(30 * 60)
                let lease = Lease(Self.media(from: content, id: id), expiresAt: expiresAt)
                return .ready(lease)
            } catch let failure as DouyinClient.Failure {
                switch failure {
                case .notFound:
                    return .notFound
                case .network, .http, .malformed:
                    return .transient
                }
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .transient
            }
        }
        inFlight[id] = InFlight(requestId: requestId, priority: priority, task: task)
        let result = await task.value
        if inFlight[id]?.requestId == requestId {
            inFlight.removeValue(forKey: id)
            if case .ready(let lease) = result {
                resolvedMediaCache.put(key: id, lease: lease)
            }
        }
        return result
    }

    /// Bridges the client-native content into the shape the pager renders.
    private static func media(from content: MediaContent, id: String) -> ResolvedMedia {
        switch content {
        case .video(let url, let width, let height):
            return .video(
                url: url.absoluteString,
                width: width,
                height: height
            )
        case .images(let slides, let music):
            return .images(
                urls: slides.map { $0.imageUrl.absoluteString },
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

    /// Cancels any in-flight resolution for `id` when the page is scrolled away.
    func cancelResolve(for id: String) {
        if let pending = inFlight.removeValue(forKey: id) {
            pending.task.cancel()
        }
    }
}
