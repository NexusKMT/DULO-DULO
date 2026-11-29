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
