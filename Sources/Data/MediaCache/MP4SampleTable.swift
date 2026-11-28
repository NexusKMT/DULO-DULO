import Foundation

/// Sample-table budget for preload: how many bytes from offset 0 are needed to
/// decode the first *N seconds*.
///
/// This replaces hand-tuned "800KB + 512KB" constants. What a player needs is a
/// duration, not a byte count — that is the shape of Media3's
/// `PreloadConfiguration(targetPreloadDurationUs:)` — and the byte range for a
/// duration is defined by the ISO/IEC 14496-12 sample table:
/// `stts` (durations) → `stsz` (sizes) → `stsc` (samples per chunk) → `stco/co64`
/// (chunk offsets).
///
/// Only the first video track is considered: the feed is video-first, and audio
/// interleaves inside the same chunks.
public enum MP4SampleTable {
    /// `moovEnd` is the end of the index; `extent` is the furthest byte needed to
    /// decode `seconds` of the first video track. Absolute file offsets.
    public struct Extent: Equatable {
        public let moovEnd: Int64
        public let extent: Int64
    }

    /// Parses one complete `moov` box (its header included) that starts at
    /// `moovStart` in the file.
    ///
    /// Returns nil when the index cannot be read unambiguously (missing tables,
    /// no video track, sizes that disagree with the sample count). Preload then
    /// keeps its conservative default instead of guessing.
    public static func firstSecondsExtent(
        moov: Data,
        moovStart: Int64,
        seconds: Double
    ) -> Extent? {
        guard seconds > 0, moovStart >= 0, moov.count >= 8 else { return nil }
        let top = parseChildren(moov, start: 0, end: moov.count)
        guard let moovBox = top.first(where: { $0.type == "moov" }) else { return nil }
        let moovEnd = moovStart + Int64(moovBox.end)

        for trak in parseChildren(moov, start: moovBox.payloadStart, end: moovBox.end)
        where trak.type == "trak" {
            guard let layout = videoTrackLayout(moov, trak: trak) else { continue }
            guard let extent = extentForSeconds(seconds: seconds, layout: layout) else { continue }
            return Extent(moovEnd: moovEnd, extent: max(moovEnd, moovStart + extent))
        }
        return nil
    }

    // MARK: - Layout

    private struct ChunkRun {
        let firstChunk: Int
        let samplesPerChunk: Int
    }

    private struct Layout {
        let timescale: Int
        /// Per-sample duration in `timescale` units, in decode order.
        let durations: [Int]
        let sizes: [Int]
        let chunkOffsets: [Int64]
        let chunkRuns: [ChunkRun]
    }

    private static func videoTrackLayout(_ data: Data, trak: Box) -> Layout? {
        guard let mdia = parseChildren(data, start: trak.payloadStart, end: trak.end)
            .first(where: { $0.type == "mdia" })
        else { return nil }
        let mediaChildren = parseChildren(data, start: mdia.payloadStart, end: mdia.end)

        // "vide" handler: a feed track can carry audio too; this picks the video one.
        guard let hdlr = mediaChildren.first(where: { $0.type == "hdlr" }),
              string(data, at: hdlr.payloadStart + 8, count: 4) == "vide"
        else { return nil }

        guard let mdhd = mediaChildren.first(where: { $0.type == "mdhd" }),
              let version = byte(data, at: mdhd.payloadStart),
              let timescale = int32(data, at: mdhd.payloadStart + (version == 1 ? 20 : 12)),
              timescale > 0
        else { return nil }

        guard let minf = mediaChildren.first(where: { $0.type == "minf" }),
              let stbl = parseChildren(data, start: minf.payloadStart, end: minf.end)
                .first(where: { $0.type == "stbl" })
        else { return nil }

        let tables = parseChildren(data, start: stbl.payloadStart, end: stbl.end)
        guard let stsz = tables.first(where: { $0.type == "stsz" }),
              let stsc = tables.first(where: { $0.type == "stsc" }),
              let chunkTable = tables.first(where: { $0.type == "stco" || $0.type == "co64" }),
              let stts = tables.first(where: { $0.type == "stts" }),
              let sampleCount = int32(data, at: stsz.payloadStart + 8),
              sampleCount > 0
        else { return nil }

        guard let durations = decodeStts(data, stts: stts, expected: sampleCount) else { return nil }

        var sizes: [Int] = []
        sizes.reserveCapacity(sampleCount)
        let uniform = int32(data, at: stsz.payloadStart + 4) ?? 0
        if uniform > 0 {
            sizes = Array(repeating: uniform, count: sampleCount)
        } else {
            // Bounded by the box, not by the end of `moov`: a truncated table
            // must fail instead of reading the next box's bytes as sample sizes.
            guard stsz.payloadStart + 12 + sampleCount * 4 <= stsz.end else { return nil }
            for index in 0..<sampleCount {
                guard let size = int32(data, at: stsz.payloadStart + 12 + index * 4) else { return nil }
                sizes.append(size)
            }
        }

        guard let runCount = int32(data, at: stsc.payloadStart + 4),
              runCount >= 0,
              stsc.payloadStart + 8 + runCount * 12 <= stsc.end
        else { return nil }
        var runs: [ChunkRun] = []
        runs.reserveCapacity(runCount)
        for index in 0..<runCount {
            let base = stsc.payloadStart + 8 + index * 12
            guard let firstChunk = int32(data, at: base),
                  let perChunk = int32(data, at: base + 4),
                  firstChunk > 0, perChunk > 0
            else { return nil }
            runs.append(ChunkRun(firstChunk: firstChunk, samplesPerChunk: perChunk))
        }

        guard let chunkCount = int32(data, at: chunkTable.payloadStart + 4),
              chunkCount >= 0
        else { return nil }
        let wide = chunkTable.type == "co64"
        guard chunkTable.payloadStart + 8 + chunkCount * (wide ? 8 : 4) <= chunkTable.end else { return nil }
        var offsets: [Int64] = []
        offsets.reserveCapacity(chunkCount)
        for index in 0..<chunkCount {
            let base = chunkTable.payloadStart + 8 + index * (wide ? 8 : 4)
            guard let offset = wide ? int64(data, at: base) : int32(data, at: base).map(Int64.init) else {
                return nil
            }
            offsets.append(offset)
        }

        return Layout(
            timescale: timescale,
            durations: durations,
            sizes: sizes,
            chunkOffsets: offsets,
            chunkRuns: runs
        )
    }

    /// Expands `(sample_count, sample_delta)` runs into one delta per sample and
    /// refuses a table whose counts do not add up to `stsz`.
    private static func decodeStts(_ data: Data, stts: Box, expected: Int) -> [Int]? {
        guard let entryCount = int32(data, at: stts.payloadStart + 4),
              entryCount >= 0,
              stts.payloadStart + 8 + entryCount * 8 <= stts.end
        else { return nil }
        var durations: [Int] = []
        durations.reserveCapacity(expected)
        for index in 0..<entryCount {
            let base = stts.payloadStart + 8 + index * 8
            guard let count = int32(data, at: base),
                  let delta = int32(data, at: base + 4),
                  count >= 0, delta >= 0
            else { return nil }
            if durations.count + count > expected { return nil }
            durations.append(contentsOf: repeatElement(delta, count: count))
        }
        return durations.count == expected ? durations : nil
    }

    // MARK: - Duration → bytes

    private static func extentForSeconds(seconds: Double, layout: Layout) -> Int64? {
        // Chunk -> first sample index and sample count, from the `stsc` runs.
        var chunkFirstSample: [Int] = []
        var chunkSampleCount: [Int] = []
        var sampleIndex = 0
        for (runIndex, run) in layout.chunkRuns.enumerated() {
            let nextFirstChunk = runIndex + 1 < layout.chunkRuns.count
                ? layout.chunkRuns[runIndex + 1].firstChunk
                : layout.chunkOffsets.count + 1
            var chunk = run.firstChunk
            while chunk < nextFirstChunk, chunk <= layout.chunkOffsets.count {
                chunkFirstSample.append(sampleIndex)
                chunkSampleCount.append(run.samplesPerChunk)
                sampleIndex += run.samplesPerChunk
                chunk += 1
            }
        }
        guard !chunkFirstSample.isEmpty, !layout.chunkOffsets.isEmpty else { return nil }

        let targetTicks = Int64((seconds * Double(layout.timescale)).rounded(.up))
        var accumulated: Int64 = 0
        var lastSample = 0
        for index in 0..<layout.durations.count {
            accumulated += Int64(layout.durations[index])
            lastSample = index
            if accumulated >= targetTicks { break }
        }

        // Which chunk holds that sample, and where the chunk ends.
        guard let chunk = chunkFirstSample.lastIndex(where: { $0 <= lastSample }) else { return nil }
        guard chunk < layout.chunkOffsets.count, chunk < chunkSampleCount.count else { return nil }
        let first = chunkFirstSample[chunk]
        guard first >= 0, first < layout.sizes.count else { return nil }
        let count = min(chunkSampleCount[chunk], layout.sizes.count - first)
        guard count > 0 else { return nil }
        let chunkBytes = layout.sizes[first..<(first + count)].reduce(Int64(0)) { $0 + Int64($1) }
        return layout.chunkOffsets[chunk] + chunkBytes
    }

    // MARK: - Box walking

    struct Box {
        let type: String
        let payloadStart: Int
        let end: Int
    }

    static func parseChildren(_ data: Data, start: Int, end: Int) -> [Box] {
        var boxes: [Box] = []
        var offset = start
        while offset + 8 <= end {
            guard let size32 = int32(data, at: offset),
                  let rawType = string(data, at: offset + 4, count: 4)
            else { break }
            var headerSize = 8
            var size = size32
            if size32 == 1 {
                guard offset + 16 <= end, let large = int64(data, at: offset + 8) else { break }
                headerSize = 16
                size = Int(large)
            } else if size32 == 0 {
                size = end - offset
            }
            guard size >= headerSize, offset + size <= end else { break }
            boxes.append(Box(type: rawType, payloadStart: offset + headerSize, end: offset + size))
            offset += size
        }
        return boxes
    }

    // MARK: - Bytes

    private static func byte(_ data: Data, at offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.index(data.startIndex, offsetBy: offset)]
    }

    private static func string(_ data: Data, at offset: Int, count: Int) -> String? {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return nil }
        return String(data: data.subdata(in: offset..<offset + count), encoding: .isoLatin1)
    }

    private static func int32(_ data: Data, at offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian })
    }

    private static func int64(_ data: Data, at offset: Int) -> Int64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        return Int64(bitPattern: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self).bigEndian })
    }
}
