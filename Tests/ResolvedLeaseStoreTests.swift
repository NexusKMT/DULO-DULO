import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

final class ResolvedLeaseStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("resolved-leases-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A persisted lease must come back byte-for-byte: the whole point is skipping
    /// the 2.0s resolve on the next launch.
    func testLeaseSurvivesARelaunch() throws {
        let expiry = Date().addingTimeInterval(3600)
        let store = ResolvedLeaseStore(directory: directory)
        store.store(.video(url: "https://api-play/play?video_id=v1", cover: "https://c/1", width: 1080, height: 1920),
                    for: "7585935782712511794", expiresAt: expiry)
        store.flushForTesting()

        let reopened = ResolvedLeaseStore(directory: directory)
        let lease = try XCTUnwrap(reopened.lease(for: "7585935782712511794"))
        XCTAssertEqual(lease.value, .video(url: "https://api-play/play?video_id=v1", cover: "https://c/1", width: 1080, height: 1920))
        XCTAssertEqual(lease.expiresAt.timeIntervalSince1970, expiry.timeIntervalSince1970, accuracy: 0.5)
    }

    /// An expired signature is a miss, not a stale 403.
    func testExpiredSignatureIsNotServed() throws {
        let store = ResolvedLeaseStore(directory: directory)
        store.store(.video(url: "https://api-play/play?video_id=v1"), for: "1", expiresAt: Date().addingTimeInterval(30))
        XCTAssertNil(store.lease(for: "1"))
    }

    func testGalleryRoundTripsWithSlides() throws {
        let slides = [
            GallerySlide(id: "1_0", imageUrl: "https://i/0", motionVideoUrl: "https://m/0", aspectRatio: 0.75)
        ]
        let store = ResolvedLeaseStore(directory: directory)
        store.store(.images(urls: ["https://i/0"], music: "https://a/bgm", slides: slides),
                    for: "42", expiresAt: Date().addingTimeInterval(3600))
        store.flushForTesting()

        let lease = try XCTUnwrap(ResolvedLeaseStore(directory: directory).lease(for: "42"))
        XCTAssertEqual(lease.value, .images(urls: ["https://i/0"], music: "https://a/bgm", slides: slides))
    }

    func testForgetDropsTheEntry() throws {
        let store = ResolvedLeaseStore(directory: directory)
        store.store(.video(url: "https://api-play/play?video_id=v1"), for: "7", expiresAt: Date().addingTimeInterval(3600))
        store.forget("7")
        XCTAssertNil(store.lease(for: "7"))
    }
}
