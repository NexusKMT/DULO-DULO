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

struct VideoItem: Identifiable, Hashable {
    var id: String
    var title: String
    var aspectRatio: Double?

    init(id: String, title: String, aspectRatio: Double? = nil) {
        self.id = id
        self.title = title
        self.aspectRatio = aspectRatio
    }
}
