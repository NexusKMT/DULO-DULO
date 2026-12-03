// 不确定的符号：无。VideoItem 的自定义 init(from:) 仅使用 KeyedDecodingContainer。

struct GallerySlide: Identifiable, Hashable, Equatable {
    let id: String
    let imageUrl: String
    let motionVideoUrl: String?
    let aspectRatio: Double?

    init(
        id: String,
        imageUrl: String,
        motionVideoUrl: String?,
        aspectRatio: Double?
    ) {
        self.id = id
        self.imageUrl = imageUrl
        self.motionVideoUrl = motionVideoUrl
        self.aspectRatio = aspectRatio
    }
}

enum PlayableMedia: Equatable {
    case video(url: String)

    case images(music: String?, slides: [GallerySlide])
}

enum MediaLoadResult {
    case ready(PlayableMedia)
    case notFound
    case failed
}

struct VideoItem: Identifiable, Hashable, Decodable {
    var id: String
    var title: String
    var aspectRatio: Double?

    init(id: String, title: String, aspectRatio: Double? = nil) {
        self.id = id
        self.title = title
        self.aspectRatio = aspectRatio
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case aspectRatio
        case ar
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.aspectRatio = VideoItem.doubleValue(in: container, forKey: .aspectRatio)
            ?? VideoItem.doubleValue(in: container, forKey: .ar)
    }

    private static func doubleValue(
        in container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let value = try? container.decode(String.self, forKey: key) {
            return Double(value)
        }
        return nil
    }
}
