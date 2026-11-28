import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

/// The preload budget is a duration (Media3's `PreloadConfiguration` shape); the
/// byte range for it comes from the ISO/IEC 14496-12 sample table, not from a
/// constant. These tests build moov boxes by hand so the table arithmetic is
/// checked without a network or a real file.
final class MP4SampleTableTests: XCTestCase {
    // MARK: Builders

    private func u32(_ value: Int) -> Data {
        var bigEndian = UInt32(value).bigEndian
        return withUnsafeBytes(of: &bigEndian) { Data($0) }
    }

    private func u64(_ value: Int64) -> Data {
        var bigEndian = UInt64(bitPattern: value).bigEndian
        return withUnsafeBytes(of: &bigEndian) { Data($0) }
    }

    private func box(_ type: String, _ payload: Data) -> Data {
        u32(8 + payload.count) + type.data(using: .isoLatin1)! + payload
    }

    private func makeMoov(
        sizes: [Int],
        chunkOffsets: [Int64],
        samplesPerChunk: Int,
        sampleDelta: Int,
        timescale: Int,
        wideOffsets: Bool = false,
        sampleCount declaredCount: Int? = nil
    ) -> Data {
        let sampleCount = declaredCount ?? sizes.count
        let mdhd = box("mdhd", u32(0) + u32(0) + u32(0) + u32(timescale) + u32(0) + Data([0x55, 0xC4]) + u32(0))
        let hdlr = box("hdlr", u32(0) + u32(0) + "vide".data(using: .isoLatin1)! + Data(repeating: 0, count: 12))
        let stsd = box("stsd", u32(0) + u32(0))
        let stts = box("stts", u32(0) + u32(1) + u32(sampleCount) + u32(sampleDelta))
        let stsc = box("stsc", u32(0) + u32(1) + u32(1) + u32(samplesPerChunk) + u32(1))
        let stsz = box("stsz", u32(0) + u32(0) + u32(sampleCount) + sizes.map(u32).reduce(Data(), +))
        var chunkPayload = u32(0) + u32(chunkOffsets.count)
        for offset in chunkOffsets {
            chunkPayload += wideOffsets ? u64(offset) : u32(Int(offset))
        }
        let stco = box(wideOffsets ? "co64" : "stco", chunkPayload)
        let stbl = box("stbl", stsd + stts + stsc + stsz + stco)
        return box("moov", box("trak", box("mdia", mdhd + hdlr + box("minf", stbl))))
    }

    // MARK: Cases

    func testTwoSecondsCoverTheWholeChunk() {
        // Three 1s samples of 1KB/2KB/3KB in one chunk at offset 5,000.
        let moov = makeMoov(
            sizes: [1_000, 2_000, 3_000],
            chunkOffsets: [5_000],
            samplesPerChunk: 3,
            sampleDelta: 1_000,
            timescale: 1_000
        )
        let extent = MP4SampleTable.firstSecondsExtent(moov: moov, moovStart: 0, seconds: 2)
        XCTAssertEqual(extent?.extent, 11_000)
        XCTAssertEqual(extent?.moovEnd, Int64(moov.count))
    }

    func testDurationShorterThanOneChunkStillReadsWholeChunk() {
        let moov = makeMoov(
            sizes: [1_000, 2_000, 3_000],
            chunkOffsets: [5_000],
            samplesPerChunk: 3,
            sampleDelta: 1_000,
            timescale: 1_000
        )
        XCTAssertEqual(
            MP4SampleTable.firstSecondsExtent(moov: moov, moovStart: 0, seconds: 1)?.extent,
            11_000
        )
    }

    func testSixtyFourBitChunkOffsets() {
        let moov = makeMoov(
            sizes: [1_000, 2_000, 3_000],
            chunkOffsets: [50_000],
            samplesPerChunk: 3,
            sampleDelta: 1_000,
            timescale: 1_000,
            wideOffsets: true
        )
        XCTAssertEqual(
            MP4SampleTable.firstSecondsExtent(moov: moov, moovStart: 0, seconds: 3)?.extent,
            56_000
        )
    }

    func testMoovStartShiftsEveryOffset() {
        let moov = makeMoov(
            sizes: [1_000, 2_000, 3_000],
            chunkOffsets: [5_000],
            samplesPerChunk: 3,
            sampleDelta: 1_000,
            timescale: 1_000
        )
        let extent = MP4SampleTable.firstSecondsExtent(moov: moov, moovStart: 4_096, seconds: 2)
        XCTAssertEqual(extent?.moovEnd, 4_096 + Int64(moov.count))
        XCTAssertEqual(extent?.extent, max(4_096 + Int64(moov.count), 4_096 + 11_000))
    }

    func testTruncatedSizeTableIsRejectedInsteadOfGuessed() {
        // stsz claims three samples but only carries one size: reading past the
        // box would treat the next box's bytes as a sample size.
        let moov = makeMoov(
            sizes: [1_000],
            chunkOffsets: [5_000],
            samplesPerChunk: 3,
            sampleDelta: 1_000,
            timescale: 1_000,
            sampleCount: 3
        )
        XCTAssertNil(MP4SampleTable.firstSecondsExtent(moov: moov, moovStart: 0, seconds: 2))
    }
}
