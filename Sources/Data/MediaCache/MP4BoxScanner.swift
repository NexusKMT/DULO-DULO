import Foundation

/// Incremental ISO-BMFF box walker.
///
/// Preload needs one answer: how many bytes from offset 0 must be on disk before
/// a player can decode frame 0. For a faststart file that is `moov.end` plus the
/// first GOP; for a file whose `moov` sits at the end it is "unknown from the
/// head", which the caller reports instead of pretending.
///
/// Why a walker and not `parseMoovBoundary(in:)` on a prefix: box headers are not
/// guaranteed to sit in the first kilobyte. A `free`/`skip`/`wide` box between
/// `ftyp` and `moov` (common on long uploads) pushed the real header past a fixed
/// probe window, so long videos silently fell back to the 800KB default and the
/// player had to fetch a 2MB `moov` over the network anyway.
///
/// The walker never buffers payload bytes: it consumes a chunk, keeps at most 16
/// bytes of header, and skips box bodies by declared size.
public struct MP4BoxScanner {
    public enum Finding: Equatable {
        /// Not enough bytes yet; feed the next chunk (they must be contiguous).
        case needMore
        /// Bounds of the `moov` box. Preload needs the bytes as well as the end:
        /// the index itself is what says how many bytes the first seconds need.
        case moov(start: Int64, end: Int64)
        /// `mdat` came before `moov`: the index is at EOF, the head is not enough.
        case mdatBeforeMoov
        /// Not a shape whose head can be budgeted (box to EOF, absurd size, …).
        case invalid
    }

    /// Box sizes above this are treated as corrupt rather than allocated for.
    public static let maximumBoxSize: Int64 = 500 * 1024 * 1024

    private var nextHeaderOffset: Int64 = 0
    private var header = Data()
    private var neededHeaderBytes = 8
    private var skipUntil: Int64?

    public init() {}

    /// Feed a chunk that starts at `chunkOffset`. Chunks must arrive in order.
    public mutating func consume(_ chunk: Data, chunkOffset: Int64) -> Finding {
        var index = 0
        while index < chunk.count {
            let absolute = chunkOffset + Int64(index)

            // Inside a box body we do not need: jump over it.
            if let skipUntil {
                if absolute < skipUntil {
                    let advance = Int(min(Int64(chunk.count - index), skipUntil - absolute))
                    index += advance
                    continue
                }
                self.skipUntil = nil
            }

            guard absolute >= nextHeaderOffset else {
                // Overlapping or out-of-order chunk: nothing this scanner can trust.
                return .invalid
            }

            let take = min(neededHeaderBytes - header.count, chunk.count - index)
            if take > 0 {
                header.append(chunk[chunk.index(chunk.startIndex, offsetBy: index)..<chunk.index(chunk.startIndex, offsetBy: index + take)])
                index += take
            }
            guard header.count == neededHeaderBytes else { return .needMore }

            switch parseHeader() {
            case .needMore:
                // A 64-bit box size widens the header to 16 bytes; keep reading.
                neededHeaderBytes = 16
                continue
            case .finding(let finding):
                return finding
            case .skip(let nextOffset):
                skipUntil = nextOffset
                nextHeaderOffset = nextOffset
                header.removeAll(keepingCapacity: true)
                neededHeaderBytes = 8
            }
        }
        return .needMore
    }

    private enum HeaderResult {
        case needMore
        case skip(Int64)
        case finding(Finding)
    }

    private func parseHeader() -> HeaderResult {
        guard let size32 = Self.readUInt32BE(header, at: 0),
              let rawType = Self.readBytes(header, at: 4, count: 4)
        else { return .needMore }

        let type = String(data: rawType, encoding: .isoLatin1) ?? ""
        var boxSize: Int64

        if size32 == 1 {
            guard neededHeaderBytes == 16 else { return .needMore }
            guard let raw = Self.readUInt64BE(header, at: 8), raw <= UInt64(Int64.max) else {
                return .finding(.invalid)
            }
            boxSize = Int64(raw)
        } else if size32 == 0 {
            // Box runs to EOF. A `moov` we cannot bound is not useful, and an
            // `mdat` that runs to EOF means the index is behind it.
            return .finding(type == "mdat" ? .mdatBeforeMoov : .invalid)
        } else {
            boxSize = Int64(size32)
        }

        guard boxSize >= neededHeaderBytes, boxSize <= Self.maximumBoxSize else {
            return .finding(.invalid)
        }
        if boxSize > Int64(Int.max) {
            return .finding(.invalid)
        }

        if type == "moov" {
            return .finding(.moov(start: nextHeaderOffset, end: nextHeaderOffset + boxSize))
        }
        if type == "mdat" {
            return .finding(.mdatBeforeMoov)
        }
        return .skip(nextHeaderOffset + boxSize)
    }

    /// Convenience for callers holding a header prefix (tests, tooling): the
    /// `moov` end if the prefix is enough to decide, otherwise nil.
    public static func moovEnd(in data: Data) -> Int64? {
        var scanner = MP4BoxScanner()
        if case .moov(_, let end) = scanner.consume(data, chunkOffset: 0) {
            return end
        }
        return nil
    }

    private static func readBytes(_ data: Data, at offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return nil }
        return data.subdata(in: offset..<offset + count)
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { buffer in
            buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian
        }
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64? {
        guard offset >= 0, offset + 8 <= data.count else { return nil }
        return data.withUnsafeBytes { buffer in
            buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self).bigEndian
        }
    }
}
