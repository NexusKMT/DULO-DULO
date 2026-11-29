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
