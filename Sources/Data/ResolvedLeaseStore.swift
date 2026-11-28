import Foundation

/// Disk memory for the one thing a cold launch otherwise has to ask Douyin for:
/// `aweme_id -> signed media URL`.
///
/// Resolving costs a measured 2.0s (n=775, p50 1.99s) and produces URLs that
/// already carry their own `x-expires`. Persisting them therefore needs no TTL of
/// its own: an entry lives exactly as long as the signature it holds, and a miss
/// after expiry is the correct answer rather than a stale 403.
final class ResolvedLeaseStore {
    static let shared = ResolvedLeaseStore()

    private struct Entry {
        let media: ResolvedMedia
        let expiresAt: Date
    }

    private struct Record: Codable {
        var expiresAt: TimeInterval
        var media: StoredMedia
    }

    private struct StoredMedia: Codable {
        var kind: String
        var url: String?
        var cover: String?
        var width: Int?
        var height: Int?
        var urls: [String]?
        var music: String?
        var slides: [StoredSlide]?
    }

    private struct StoredSlide: Codable {
        var id: String
        var imageUrl: String
        var motion: String?
        var ar: Double?
    }

    private let lock = NSLock()
    private let directoryOverride: URL?
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private let queue = DispatchQueue(label: "dev.dulo.resolvedLeases", qos: .utility)
    private var pendingWrite: DispatchWorkItem?
    private let capacity = 2048

    /// `directory` exists so tests can round-trip in a temp dir instead of the
    /// real Caches folder.
    init(directory: URL? = nil) {
        self.directoryOverride = directory
    }

    private var fileURL: URL {
        if let directoryOverride {
            return directoryOverride.appendingPathComponent("leases.json")
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("dev.dulo.resolved", isDirectory: true)
            .appendingPathComponent("leases.json")
    }

    /// Test hook: flush the debounced write synchronously.
    func flushForTesting() {
        writeNow()
    }

    /// Fresh entry for `id`, or nil when it never existed, was evicted, or its
    /// signature has expired.
    func lease(for id: String) -> Lease<ResolvedMedia>? {
        lock.lock()
        loadIfNeededLocked()
        let entry = entries[id]
        lock.unlock()
        guard let entry, entry.expiresAt.timeIntervalSinceNow > Lease<ResolvedMedia>.defaultRenewalMargin else {
            return nil
        }
        return Lease(entry.media, expiresAt: entry.expiresAt)
    }

    func store(_ media: ResolvedMedia, for id: String, expiresAt: Date) {
        guard expiresAt.timeIntervalSinceNow > Lease<ResolvedMedia>.defaultRenewalMargin else { return }
        lock.lock()
        loadIfNeededLocked()
        entries[id] = Entry(media: media, expiresAt: expiresAt)
        if entries.count > capacity {
            let oldest = entries.min { $0.value.expiresAt < $1.value.expiresAt }
            if let oldest { entries.removeValue(forKey: oldest.key) }
        }
        lock.unlock()
        scheduleWrite()
    }

    func forget(_ id: String) {
        lock.lock()
        loadIfNeededLocked()
        let removed = entries.removeValue(forKey: id) != nil
        lock.unlock()
        // Deletion is rare (a post that vanished) and must not be lost to the
        // debounce: write it out now so the next launch cannot resurrect it.
        if removed { queue.sync { writeNow() } }
    }

    // MARK: - Persistence

    private func loadIfNeededLocked() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let records = try? JSONDecoder().decode([String: Record].self, from: data) else {
            return
        }
        let now = Date()
        for (id, record) in records {
            let expiry = Date(timeIntervalSince1970: record.expiresAt)
            guard expiry > now, let media = Self.media(from: record.media) else { continue }
            entries[id] = Entry(media: media, expiresAt: expiry)
        }
    }

    private func scheduleWrite() {
        lock.lock()
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeNow() }
        pendingWrite = work
        lock.unlock()
        // A resolve storm writes once per settle, not once per video.
        queue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func writeNow() {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        let records = snapshot.mapValues {
            Record(expiresAt: $0.expiresAt.timeIntervalSince1970, media: Self.stored(from: $0.media))
        }
        guard let data = try? JSONEncoder().encode(records) else { return }
        let url = fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Media <-> Record

    private static func stored(from media: ResolvedMedia) -> StoredMedia {
        switch media {
        case .video(let url, let cover, let width, let height):
            return StoredMedia(kind: "video", url: url, cover: cover, width: width, height: height)
        case .images(let urls, let music, let slides):
            return StoredMedia(
                kind: "images",
                urls: urls,
                music: music,
                slides: slides.map {
                    StoredSlide(id: $0.id, imageUrl: $0.imageUrl, motion: $0.motionVideoUrl, ar: $0.aspectRatio)
                }
            )
        }
    }

    private static func media(from stored: StoredMedia) -> ResolvedMedia? {
        switch stored.kind {
        case "video":
            guard let url = stored.url else { return nil }
            return .video(url: url, cover: stored.cover, width: stored.width ?? 0, height: stored.height ?? 0)
        case "images":
            let slides = (stored.slides ?? []).map {
                GallerySlide(id: $0.id, imageUrl: $0.imageUrl, motionVideoUrl: $0.motion, aspectRatio: $0.ar)
            }
            return .images(urls: stored.urls ?? [], music: stored.music, slides: slides)
        default:
            return nil
        }
    }
}
