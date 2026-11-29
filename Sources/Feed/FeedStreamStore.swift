import SwiftUI

struct FeedStreamItem {
    let streamId: Int64
    let video: VideoItem
}

@MainActor
final class FeedStreamStore: ObservableObject {
    @Published private(set) var items: [FeedStreamItem] = []
    @Published var activeStreamId: Int64 = 0
    var prewarmStreamId: Int64? = nil
    var visibleStreamIds: Set<Int64> = []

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
            visibleStreamIds = [first.streamId]
        }
        if items.count > 1 {
            prewarmStreamId = items[1].streamId
        }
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
