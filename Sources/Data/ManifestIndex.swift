struct ManifestIndex: Decodable {
    let schemaVersion: Int
    let shardSize: Int
    let count: Int
    let shards: [ShardRef]

    var isUsable: Bool { schemaVersion == 2 && !shards.isEmpty && shardSize > 0 && count > 0 }
}

struct ShardRef: Decodable {
    let p: String
    let n: Int
}

struct ManifestItem: Decodable {
    let title: String
    let id: String
    let ar: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        ar = try? c.decodeIfPresent(Double.self, forKey: .ar)
    }

    private enum CodingKeys: String, CodingKey { case title, id, ar }
}

struct ManifestShard: Decodable {
    let items: [ManifestItem]
}
