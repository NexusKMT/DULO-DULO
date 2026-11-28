import Foundation

/// One framed record, ready to POST.
struct TelemetryRecord: Equatable {
    /// From the payload's `event_id`; the sink acknowledges by identity, so a
    /// concurrent append cannot make an acknowledgement drop the wrong record.
    let eventID: String
    /// One JSON object, UTF-8, no trailing newline.
    let payload: Data

    var byteCount: Int { payload.count }
}

/// Append-only write-ahead log for events that could not be delivered yet.
///
/// `docs/TELEMETRY.md` §5. Frame layout, big endian:
///
///     [ uint32 payload length ][ uint32 CRC-32 payload ][ payload … ]
///
/// * **Torn tail is expected.** A kill between `write` and `fsync` leaves a
///   partial frame; the scan stops at the first frame whose length or CRC does
///   not check out and the tail is cut back on the next prepare. Frames *before*
///   it are still good, which a JSONL file cannot promise once a line is
///   truncated in the middle.
/// * **Durable append.** Every record is `fsync`ed before `append` returns, and
///   a record is deleted only after the sink answered 2xx.
/// * **Capped, drop-oldest.** Compaction keeps the newest 75% so the rewrite
///   cost is amortised instead of paid on every append once the cap is reached.
/// * **Never on the main thread.** The client calls this from a utility queue;
///   the only synchronous caller is a test.
final class TelemetryStore {
    struct Configuration: Equatable {
        var maxBytes: Int = 2_000_000
        var maxEvents: Int = 5_000
        /// One runaway record (a MetricKit blob) must not evict a day of events.
        var maxRecordBytes: Int = 64 * 1024
        var fileName: String = "telemetry.wal"

        init(
            maxBytes: Int = 2_000_000,
            maxEvents: Int = 5_000,
            maxRecordBytes: Int = 64 * 1024,
            fileName: String = "telemetry.wal"
        ) {
            self.maxBytes = maxBytes
            self.maxEvents = maxEvents
            self.maxRecordBytes = maxRecordBytes
            self.fileName = fileName
        }
    }

    static let frameHeaderBytes = 8

    let directory: URL
    let configuration: Configuration

    private let lock = NSLock()
    private var eventCountCache = 0
    private var rejectedCount = 0
    private var isPrepared = false

    var fileURL: URL {
        directory.appendingPathComponent(configuration.fileName)
    }

    init(directory: URL, configuration: Configuration = Configuration()) {
        self.directory = directory
        self.configuration = configuration
    }

    /// Production location: `Application Support/dev.dulo.telemetry/`.
    static func applicationSupport(
        configuration: Configuration = Configuration()
    ) -> TelemetryStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return TelemetryStore(
            directory: base.appendingPathComponent("dev.dulo.telemetry", isDirectory: true),
            configuration: configuration
        )
    }

    // MARK: Observability

    var eventCount: Int {
        locked {
            prepareLocked()
            return eventCountCache
        }
    }

    var byteSize: Int {
        locked { Self.fileSize(at: fileURL) }
    }

    var isEmpty: Bool { eventCount == 0 }

    /// Records refused because they were too large or could not be encoded.
    var rejectedRecordCount: Int {
        locked { rejectedCount }
    }

    // MARK: Appending

    @discardableResult
    func append(_ event: TelemetryEvent) -> Bool {
        guard let payload = try? event.encodedLine() else {
            locked { rejectedCount += 1 }
            return false
        }
        return appendFrame(payload: payload, eventID: event.eventID)
    }

    @discardableResult
    func appendFrame(payload: Data, eventID: String) -> Bool {
        locked {
            prepareLocked()
            guard payload.count <= configuration.maxRecordBytes else {
                rejectedCount += 1
                return false
            }
            var frame = Data(capacity: payload.count + Self.frameHeaderBytes)
            frame.append(contentsOf: Self.bigEndianBytes(UInt32(payload.count)))
            frame.append(contentsOf: Self.bigEndianBytes(CRC32.checksum(payload)))
            frame.append(payload)

            guard writeAppending(frame) else {
                rejectedCount += 1
                return false
            }
            eventCountCache += 1
            enforceCapsLocked()
            return true
        }
    }

    // MARK: Reading

    /// The next batch to POST, oldest first. Deletes nothing: the sink's 2xx is
    /// what removes a record.
    func records(limit: Int = 50, maxBytes: Int = 200_000) -> [TelemetryRecord] {
        locked {
            prepareLocked()
            guard limit > 0 else { return [] }
            let payloads = payloadsLocked()
            var records: [TelemetryRecord] = []
            var invalid = 0
            let scanBudget = max(limit * 4, limit + 10)
            for payload in payloads {
                guard let eventID = Self.eventID(from: payload) else {
                    invalid += 1
                    continue
                }
                records.append(TelemetryRecord(eventID: eventID, payload: payload))
                if records.count >= scanBudget { break }
            }
            // A payload without an `event_id` can never be acknowledged, so it
            // must not sit at the head of the queue forever.
            if invalid > 0 {
                rewriteLocked(payloads.filter { Self.eventID(from: $0) != nil })
            }
            return Self.selectBatch(from: records, limit: limit, maxBytes: maxBytes)
        }
    }

    /// Pure batch selection, so the batching rule is testable without a file.
    /// Always returns one record when available, even if it alone exceeds
    /// `maxBytes`: refusing it would wedge the queue.
    static func selectBatch(
        from records: [TelemetryRecord],
        limit: Int,
        maxBytes: Int
    ) -> [TelemetryRecord] {
        guard limit > 0 else { return [] }
        var selected: [TelemetryRecord] = []
        var bytes = 0
        for record in records {
            if selected.count >= limit { break }
            if !selected.isEmpty && bytes + record.byteCount > maxBytes { break }
            selected.append(record)
            bytes += record.byteCount
        }
        return selected
    }

    @discardableResult
    func acknowledge(eventIDs: Set<String>) -> Int {
        guard !eventIDs.isEmpty else { return 0 }
        return locked {
            prepareLocked()
            let payloads = payloadsLocked()
            let kept = payloads.filter { payload in
                guard let eventID = Self.eventID(from: payload) else { return false }
                return !eventIDs.contains(eventID)
            }
            guard kept.count != payloads.count else { return 0 }
            rewriteLocked(kept)
            return payloads.count - kept.count
        }
    }

    func removeAll() {
        locked {
            prepareLocked()
            rewriteLocked([])
            rejectedCount = 0
        }
    }

    // MARK: Preparation

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func prepareLocked() {
        guard !isPrepared else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = directory
        try? target.setResourceValues(values)
        #endif
        let scan = scanLocked()
        eventCountCache = scan.payloads.count
        // Cut a torn tail so the next append starts on a frame boundary.
        if scan.validEnd < scan.totalBytes {
            rewriteLocked(scan.payloads)
        }
        isPrepared = true
    }

    // MARK: Scanning

    private struct ScanResult {
        let payloads: [Data]
        let validEnd: Int
        let totalBytes: Int
    }

    private func payloadsLocked() -> [Data] {
        scanLocked().payloads
    }

    private func scanLocked() -> ScanResult {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return ScanResult(payloads: [], validEnd: 0, totalBytes: 0)
        }
        let bytes = [UInt8](data)
        var payloads: [Data] = []
        var offset = 0

        while offset + Self.frameHeaderBytes <= bytes.count {
            let length = Int(Self.readBigEndian(bytes, at: offset))
            let expected = Self.readBigEndian(bytes, at: offset + 4)
            let start = offset + Self.frameHeaderBytes
            // `length == 0` is not a frame we ever write; treat it as corruption
            // rather than an infinite source of empty records.
            guard length > 0, start + length <= bytes.count else { break }
            let payload = Data(bytes[start..<(start + length)])
            guard CRC32.checksum(payload) == expected else { break }
            payloads.append(payload)
            offset = start + length
        }

        return ScanResult(payloads: payloads, validEnd: offset, totalBytes: bytes.count)
    }

    // MARK: IO

    private func writeAppending(_ frame: Data) -> Bool {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            _ = FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: frame)
            // The requirement: a record survives a kill once the call returns.
            try handle.synchronize()
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    private func rewriteLocked(_ payloads: [Data]) -> Bool {
        var bytes = Data()
        bytes.reserveCapacity(payloads.reduce(0) { $0 + $1.count + Self.frameHeaderBytes })
        for payload in payloads {
            bytes.append(contentsOf: Self.bigEndianBytes(UInt32(payload.count)))
            bytes.append(contentsOf: Self.bigEndianBytes(CRC32.checksum(payload)))
            bytes.append(payload)
        }
        do {
            if bytes.isEmpty {
                try Data().write(to: fileURL, options: .atomic)
            } else {
                // `.atomic` writes a sibling temp file and renames it, so a crash
                // mid-compaction leaves the previous log intact.
                try bytes.write(to: fileURL, options: .atomic)
            }
            eventCountCache = payloads.count
            return true
        } catch {
            return false
        }
    }

    /// Drop-oldest, keep the newest 75%: the rewrite is amortised over many
    /// appends instead of running on every single one at the cap.
    private func enforceCapsLocked() {
        let size = Self.fileSize(at: fileURL)
        guard size > configuration.maxBytes || eventCountCache > configuration.maxEvents else { return }

        let payloads = payloadsLocked()
        guard !payloads.isEmpty else { return }

        let targetBytes = max(1, configuration.maxBytes * 3 / 4)
        let targetCount = max(1, configuration.maxEvents * 3 / 4)

        var kept: [Data] = []
        var keptBytes = 0
        for payload in payloads.reversed() {
            let cost = payload.count + Self.frameHeaderBytes
            if kept.count + 1 > targetCount { break }
            if keptBytes + cost > targetBytes && !kept.isEmpty { break }
            kept.append(payload)
            keptBytes += cost
        }
        kept.reverse()

        guard kept.count < payloads.count else { return }
        rewriteLocked(kept)
    }

    // MARK: Parsing

    static func eventID(from payload: Data) -> String? {
        guard let identity = try? JSONDecoder().decode(PayloadIdentity.self, from: payload),
              !identity.eventID.isEmpty
        else { return nil }
        return identity.eventID
    }

    private struct PayloadIdentity: Decodable {
        let eventID: String

        enum CodingKeys: String, CodingKey {
            case eventID = "event_id"
        }
    }

    // MARK: Bytes

    static func fileSize(at url: URL) -> Int {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber
        else { return 0 }
        return size.intValue
    }

    static func bigEndianBytes(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    static func readBigEndian(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}

/// CRC-32 (IEEE 802.3), the frame checksum. Hand-rolled because Foundation ships
/// no checksum and pulling zlib into the app for 12 lines is not worth it.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}
