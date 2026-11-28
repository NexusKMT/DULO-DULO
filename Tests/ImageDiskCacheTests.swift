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
        defer { diskCache.clearAll() }

        let testUrl = URL(string: "https://example.com/images/test.jpg?token=abc")!
        let rawBytes = Data("TestImageDataPayload_12345".utf8)

        XCTAssertFalse(diskCache.contains(url: testUrl))
        diskCache.store(data: rawBytes, for: testUrl)

        XCTAssertTrue(diskCache.contains(url: testUrl))
        let fetched = diskCache.data(for: testUrl)
        XCTAssertNotNil(fetched)
        XCTAssertEqual(fetched, rawBytes)
    }
}
