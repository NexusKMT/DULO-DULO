import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

final class ManifestShardTests: XCTestCase {
    /// The exact shape `build_shards.py` publishes.
    func testIndexDecodesAndIsUsable() throws {
        let json = """
        {"schemaVersion":2,"build":"388d50f6","shardSize":200,"count":28287,
         "shards":[{"p":"s/388d50f6/00000.json","n":200,"b":43941},
                   {"p":"s/388d50f6/00141.json","n":87,"b":19021}]}
        """
        let index = try JSONDecoder().decode(ManifestIndex.self, from: Data(json.utf8))
        XCTAssertTrue(index.isUsable)
        XCTAssertEqual(index.count, 28287)
        XCTAssertEqual(index.shards.count, 2)
        XCTAssertEqual(index.shards.last?.n, 87)
        XCTAssertEqual(index.shards.first?.p, "s/388d50f6/00000.json")
    }

    /// A future schema must fall back to the single manifest, not half-render.
    func testFutureSchemaIsRejected() throws {
        let json = #"{"schemaVersion":3,"build":"x","shardSize":200,"count":1,"shards":[{"p":"s/x/0.json","n":1}]}"#
        let index = try JSONDecoder().decode(ManifestIndex.self, from: Data(json.utf8))
        XCTAssertFalse(index.isUsable)
    }

    func testShardItemsKeepManifestOrderAndDefaults() throws {
        let json = """
        {"items":[{"id":"1","title":"a","ar":0.5625},{"id":"2","title":"b"}]}
        """
        let shard = try JSONDecoder().decode(ManifestShard.self, from: Data(json.utf8))
        XCTAssertEqual(shard.items.map(\.id), ["1", "2"])
        XCTAssertEqual(shard.items[0].ar ?? 0, 0.5625, accuracy: 0.0001)
        XCTAssertNil(shard.items[1].ar)
    }

    /// Shards arrive after the first page is already playing: appending must grow
    /// the pool without disturbing the round in progress.
    func testQueueAppendKeepsCurrentRoundAndGrowsPool() {
        var random = SystemRandomNumberGenerator()
        let first = (0..<8).map { VideoItem(id: "a\($0)", title: "a") }
        let queue = ShuffledVideoQueue(videos: first, random: random)
        XCTAssertEqual(queue.itemsCount, 8)

        queue.append((0..<4).map { VideoItem(id: "b\($0)", title: "b") })
        XCTAssertEqual(queue.itemsCount, 12)

        // Every id is still served once per round; no duplicate from the append.
        var seen = Set<String>()
        for _ in 0..<12 { seen.insert(queue.next().id) }
        XCTAssertEqual(seen.count, 12)
    }

    func testQueueAppendRejectsEmptyBatch() {
        var random = SystemRandomNumberGenerator()
        let queue = ShuffledVideoQueue(videos: [VideoItem(id: "1", title: "t")], random: random)
        queue.append([])
        XCTAssertEqual(queue.itemsCount, 1)
    }
}
