struct ManifestIndex: Decodable {
    let shards: [ShardRef]
}

struct ShardRef: Decodable {
    let p: String
}

struct ManifestItem: Decodable {
    let title: String
    let id: String
    let ar: Double?
}

struct ManifestShard: Decodable {
    let items: [ManifestItem]
}
