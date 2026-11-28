import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

/// `MP4BoxScanner` decides how many bytes preload must put on disk before a
/// player can decode frame 0. The long-video case is the regression that
/// mattered: a `free` box pushed `moov` past the old fixed 1KB probe, so a 2MB
/// index was never covered and playback fetched it over the network.
final class MP4BoxScannerTests: XCTestCase {
    // MARK: Fixtures

    private func box(_ type: String, size: UInt32, payload: Int = 0) -> Data {
        var data = Data()
        var bigEndian = size.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        data.append(type.data(using: .isoLatin1)!)
        data.append(Data(repeating: 0, count: max(0, payload)))
        return data
    }

    private func largeBox(_ type: String, size: UInt64) -> Data {
        var data = Data()
        var one: UInt32 = UInt32(1).bigEndian
        withUnsafeBytes(of: &one) { data.append(contentsOf: $0) }
        data.append(type.data(using: .isoLatin1)!)
        var bigEndian = size.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// Feeds `data` in fixed-size chunks, the way `URLSession` delivers a body.
    private func scan(_ data: Data, chunkSize: Int) -> MP4BoxScanner.Finding {
        var scanner = MP4BoxScanner()
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            let finding = scanner.consume(data.subdata(in: offset..<end), chunkOffset: Int64(offset))
            if finding != .needMore { return finding }
            offset = end
        }
        return .needMore
    }

    // MARK: Head moov

    func testFaststartMoov() {
        var data = box("ftyp", size: 32, payload: 24)
        data.append(box("moov", size: 133_717))
        XCTAssertEqual(MP4BoxScanner.moovEnd(in: data), 133_749)
        XCTAssertEqual(scan(data, chunkSize: 7), .moov(start: 32, end: 133_749))
    }

    func testMoovBehindFreeBoxOnLongVideo() {
        // 42-minute upload: ftyp, a 4KB `free`, then a 2,022,417-byte `moov`.
        var data = box("ftyp", size: 32, payload: 24)
        data.append(box("free", size: 4_096, payload: 4_096 - 8))
        data.append(box("moov", size: 2_022_417))
        let expected = Int64(32 + 4_096 + 2_022_417)

        XCTAssertEqual(MP4BoxScanner.moovEnd(in: data), expected)
        XCTAssertEqual(scan(data, chunkSize: 512), .moov(start: 4_128, end: expected))
        XCTAssertEqual(scan(data, chunkSize: 1), .moov(start: 4_128, end: expected))
    }

    func testMoovWith64BitSize() {
        let data = largeBox("moov", size: 2_000_000)
        XCTAssertEqual(MP4BoxScanner.moovEnd(in: data), 2_000_000)
        XCTAssertEqual(scan(data, chunkSize: 3), .moov(start: 0, end: 2_000_000))
    }

    // MARK: Not budgetable from the head

    func testMdatFirstMeansIndexAtEnd() {
        var data = box("ftyp", size: 32, payload: 24)
        data.append(box("mdat", size: 100_000))
        XCTAssertNil(MP4BoxScanner.moovEnd(in: data))
        XCTAssertEqual(scan(data, chunkSize: 64), .mdatBeforeMoov)
    }

    func testMoovToEndOfFileIsRejected() {
        var data = Data()
        var zero: UInt32 = 0
        withUnsafeBytes(of: &zero) { data.append(contentsOf: $0) }
        data.append("moov".data(using: .isoLatin1)!)
        XCTAssertNil(MP4BoxScanner.moovEnd(in: data))
    }

    func testAbsurdBoxSizeIsRejected() {
        var data = Data()
        var huge: UInt32 = UInt32(0x7FFF_FFFF).bigEndian
        withUnsafeBytes(of: &huge) { data.append(contentsOf: $0) }
        data.append("moov".data(using: .isoLatin1)!)
        XCTAssertNil(MP4BoxScanner.moovEnd(in: data))
    }

    func testParseMoovBoundaryStillAgreesWithTheScanner() {
        var data = box("ftyp", size: 32, payload: 24)
        data.append(box("moov", size: 2_022_417))
        XCTAssertEqual(
            MediaPreloadManager.parseMoovBoundary(in: data),
            MP4BoxScanner.moovEnd(in: data)
        )
    }
}
