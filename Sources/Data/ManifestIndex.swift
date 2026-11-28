import Foundation

/// `GET /manifest.index.json` — the sharded feed's table of contents.
///
/// The single `manifest.json` is 6.8 MB / 28,287 items and had to be decoded
/// before the first page could resolve. The index is ~7 KB and every shard it
/// points at is ~44 KB, so a cold launch decodes 200 items instead of 28,287.
struct ManifestIndex: Decodable {
    let schemaVersion: Int
    /// Content stamp of the manifest this index was cut from (`s/<build>/…`).
    /// Shard paths are immutable per build, so a stamp change means the queue
    /// must be rebuilt rather than spliced.
    let build: String
    let shardSize: Int
    let count: Int
    let shards: [ShardRef]

    var isUsable: Bool { schemaVersion == 2 && !shards.isEmpty && shardSize > 0 && count > 0 }
}

struct ShardRef: Decodable {
    /// Path relative to the server root, e.g. `s/388d50f6/00000.json`.
    let p: String
    /// Items in this shard; the last one is the only one allowed to be short.
    let n: Int
}

/// One entry of a shard: the identity the feed plays, nothing else.
struct ManifestItem: Decodable {
    let title: String
    let id: String
    /// width / height, written by `build_manifest.py`; nil for 图文 and older catalogs.
    let ar: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        ar = try? c.decodeIfPresent(Double.self, forKey: .ar)
    }

    private enum CodingKeys: String, CodingKey { case title, id, ar }
}

/// `GET /s/<build>/00000.json`.
struct ManifestShard: Decodable {
    let items: [ManifestItem]
}
