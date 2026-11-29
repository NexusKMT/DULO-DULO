struct GallerySlide: Identifiable, Hashable, Equatable {
    let id: String
    let imageUrl: String
    let motionVideoUrl: String?
    /// The slide's own `width / height`. `nil` means "unknown upstream" and the
    /// slide inherits the post's mode instead of guessing.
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

/// What a resolved identity actually contains: a video stream or an image/gallery post.
enum ResolvedMedia: Equatable {
    case video(url: String)

    /// `music` is the post's background track; it loops while the images/slides show.
    case images(music: String?, slides: [GallerySlide])
}
