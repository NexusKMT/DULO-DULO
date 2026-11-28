import XCTest
#if canImport(UIKit)
@testable import Dulo

final class ManifestCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("dulo-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var body: Data { Data(#"{"schemaVersion":1,"items":[]}"#.utf8) }

    func testRoundTripValidatesAgainstSidecar() throws {
        let cache = ManifestCache(directory: directory)
        XCTAssertNil(cache.validatedBody(), "no cache yet")

        try cache.store(body: body, etag: "\"v1\"", lastModified: "Fri, 27 Nov 2026 22:13:20 GMT")

        XCTAssertEqual(cache.validatedBody(), body)
        XCTAssertEqual(cache.sidecar?.etag, "\"v1\"")
        XCTAssertEqual(cache.sidecar?.byteCount, body.count)
        XCTAssertEqual(cache.sidecar?.sha256, ManifestCache.sha256(body))
    }

    func testTruncatedBodyIsRejected() throws {
        let cache = ManifestCache(directory: directory)
        try cache.store(body: body, etag: "\"v1\"", lastModified: nil)
        try body.prefix(8).write(to: cache.bodyURL)

        XCTAssertNil(cache.validatedBody(), "a short body must not be served")
    }

    func testTamperedBodyIsRejected() throws {
        let cache = ManifestCache(directory: directory)
        try cache.store(body: body, etag: "\"v1\"", lastModified: nil)
        var tampered = body
        tampered[0] = 0x20
        try tampered.write(to: cache.bodyURL)

        XCTAssertNil(cache.validatedBody(), "checksum covers content, not just length")
    }

    func testSecondStoreLeavesNoTemporaryFiles() throws {
        let cache = ManifestCache(directory: directory)
        try cache.store(body: body, etag: "\"v1\"", lastModified: nil)
        try cache.store(body: Data(#"{"schemaVersion":1,"items":[{"id":"a","title":"t"}]}"#.utf8),
                        etag: "\"v2\"", lastModified: nil)

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.contains(".tmp-") }
        XCTAssertTrue(leftovers.isEmpty)
    }
}
#endif
