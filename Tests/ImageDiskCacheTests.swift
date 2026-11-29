import XCTest
#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

final class ImageDiskCacheTests: XCTestCase {
    func testStoreAndRead() {
        let uniqueDir = "TestImageDiskCache_\(UUID().uuidString)"
        let diskCache = ImageDiskCache(directoryName: uniqueDir)
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(uniqueDir, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let testUrl = URL(string: "https://example.com/images/test.jpg?token=abc")!
        let rawBytes = Data("TestImageDataPayload_12345".utf8)

        XCTAssertNil(diskCache.data(for: testUrl))
        diskCache.store(data: rawBytes, for: testUrl)
        XCTAssertEqual(diskCache.data(for: testUrl), rawBytes)
    }
}
