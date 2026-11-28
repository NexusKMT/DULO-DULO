import CryptoKit
import Foundation

/// Disk copy of the manifest: body plus a sidecar. `URLCache` is not an option —
/// a ~6.8MB response is rejected by the "5% of disk capacity" rule, so a 304 would
/// silently re-download the whole document every launch.
///
/// Write order is body-then-sidecar: a crash in between costs one extra 200 on the
/// next launch and never serves bytes that disagree with the sidecar.
struct ManifestCache {
    struct Sidecar: Codable {
        let etag: String?
        let lastModified: String?
        let byteCount: Int
        let sha256: String
    }

    enum Failure: Error {
        case write(code: Int32)
        case rename(code: Int32)
    }

    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    static func standard() -> ManifestCache {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return ManifestCache(directory: base.appendingPathComponent("Dulo/manifest", isDirectory: true))
    }

    var bodyURL: URL { directory.appendingPathComponent("manifest.json") }
    var sidecarURL: URL { directory.appendingPathComponent("manifest.meta.json") }

    var sidecar: Sidecar? {
        guard let data = try? Data(contentsOf: sidecarURL) else { return nil }
        return try? JSONDecoder().decode(Sidecar.self, from: data)
    }

    /// Returns the cached body only when it still matches the sidecar.
    func validatedBody() -> Data? {
        guard let body = try? Data(contentsOf: bodyURL, options: [.mappedIfSafe]),
              let meta = sidecar,
              body.count == meta.byteCount,
              Self.sha256(body) == meta.sha256
        else { return nil }
        return body
    }

    func store(body: Data, etag: String?, lastModified: String?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.atomicWrite(body, to: bodyURL)
        let meta = Sidecar(etag: etag, lastModified: lastModified,
                           byteCount: body.count, sha256: Self.sha256(body))
        try Self.atomicWrite(try JSONEncoder().encode(meta), to: sidecarURL)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// temp → write loop → fsync → rename → directory fsync.
    private static func atomicWrite(_ data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else { throw Failure.write(code: errno) }
        defer { close(fd) }

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw Failure.write(code: errno)
                }
                offset += written
            }
        }

        guard fsync(fd) == 0 else { throw Failure.write(code: errno) }
        guard rename(temp.path, url.path) == 0 else {
            unlink(temp.path)
            throw Failure.rename(code: errno)
        }
        let dirFD = open(url.deletingLastPathComponent().path, O_RDONLY)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
    }
}
