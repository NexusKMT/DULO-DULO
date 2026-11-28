import XCTest

#if canImport(UIKit)
@testable import Dulo
#else
@testable import DuloCore
#endif

/// The WAL (`docs/TELEMETRY.md` §5): framed appends, torn-tail recovery, CRC
/// rejection, delete-only-on-ack and drop-oldest caps.
final class TelemetryStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("telemetry-wal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        directory = nil
        try super.tearDownWithError()
    }

    private func makeStore(
        maxBytes: Int = 1_000_000,
        maxEvents: Int = 5_000,
        maxRecordBytes: Int = 64 * 1024
    ) -> TelemetryStore {
        TelemetryStore(
            directory: directory,
            configuration: TelemetryStore.Configuration(
                maxBytes: maxBytes,
                maxEvents: maxEvents,
                maxRecordBytes: maxRecordBytes
            )
        )
    }

    private func event(_ name: String = "test") -> TelemetryEvent {
        TelemetryEvent(eventName: "dulo.\(name)", severity: .info, attributes: ["n": .int(1)])
    }

    // MARK: Round trip

    func testAppendThenReadReturnsTheSamePayload() throws {
        let store = makeStore()
        let appended = event()
        XCTAssertTrue(store.append(appended))
        XCTAssertEqual(store.eventCount, 1)

        let records = store.records()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.eventID, appended.eventID)
        XCTAssertEqual(records.first?.payload, try appended.encodedLine())
    }

    func testRecordsAreOldestFirst() {
        let store = makeStore()
        let ids = (0..<3).map { index -> String in
            let event = event("e\(index)")
            store.append(event)
            return event.eventID
        }
        XCTAssertEqual(store.records().map(\.eventID), ids)
    }

    func testAcknowledgementRemovesOnlyTheNamedRecords() {
        let store = makeStore()
        let first = event("first")
        let second = event("second")
        store.append(first)
        store.append(second)

        XCTAssertEqual(store.acknowledge(eventIDs: [first.eventID]), 1)
        XCTAssertEqual(store.records().map(\.eventID), [second.eventID])
        XCTAssertEqual(store.eventCount, 1)
    }

    func testAppendAfterPeekSurvivesTheAcknowledgement() {
        let store = makeStore()
        let first = event("first")
        store.append(first)
        XCTAssertEqual(store.records().count, 1)

        let second = event("second")
        store.append(second)
        store.acknowledge(eventIDs: [first.eventID])

        XCTAssertEqual(store.records().map(\.eventID), [second.eventID])
    }

    // MARK: Crash safety

    func testTornTailIsDroppedAndTheLogStaysUsable() throws {
        let store = makeStore()
        let kept = event("kept")
        store.append(kept)
        store.append(event("torn"))

        // A kill between write and fsync leaves a partial frame.
        let url = store.fileURL
        let full = try Data(contentsOf: url)
        try full.dropLast(3).write(to: url)

        let reopened = makeStore()
        XCTAssertEqual(reopened.records().map(\.eventID), [kept.eventID])

        let next = event("next")
        XCTAssertTrue(reopened.append(next))
        XCTAssertEqual(makeStore().records().map(\.eventID), [kept.eventID, next.eventID])
    }

    func testCorruptedFrameStopsTheScanInsteadOfReturningGarbage() throws {
        let store = makeStore()
        let first = event("first")
        store.append(first)
        store.append(event("second"))

        let url = store.fileURL
        var bytes = [UInt8](try Data(contentsOf: url))
        // Flip a byte inside the second frame's payload: its CRC no longer matches.
        let secondFrameStart = TelemetryStore.frameHeaderBytes + (try first.encodedLine().count)
        bytes[secondFrameStart + TelemetryStore.frameHeaderBytes + 2] ^= 0xFF
        try Data(bytes).write(to: url)

        XCTAssertEqual(makeStore().records().map(\.eventID), [first.eventID])
    }

    func testOversizedRecordIsRejectedWithoutTouchingTheLog() {
        let store = makeStore(maxRecordBytes: 64)
        XCTAssertFalse(store.append(event("too-big")))
        XCTAssertEqual(store.eventCount, 0)
        XCTAssertEqual(store.rejectedRecordCount, 1)
    }

    // MARK: Caps

    func testCapsKeepTheNewestEvents() {
        let store = makeStore(maxEvents: 10)
        var ids: [String] = []
        for index in 0..<40 {
            let event = event("e\(index)")
            store.append(event)
            ids.append(event.eventID)
        }
        let remaining = store.records(limit: 100).map(\.eventID)
        XCTAssertLessThanOrEqual(remaining.count, 10)
        XCTAssertEqual(remaining.last, ids.last)
        XCTAssertFalse(remaining.contains(ids.first!))
    }

    func testByteCapTriggersCompactionBeforeTheFileGrowsUnbounded() {
        let store = makeStore(maxBytes: 8_000)
        for index in 0..<200 {
            store.append(event("payload-\(index)-\(String(repeating: "x", count: 40))"))
        }
        XCTAssertLessThanOrEqual(store.byteSize, 8_000)
        XCTAssertGreaterThan(store.eventCount, 0)
    }

    // MARK: Batching

    func testSelectBatchRespectsLimitAndByteBudgetButNeverWedges() {
        let records = (0..<5).map { index in
            TelemetryRecord(eventID: "\(index)", payload: Data(repeating: 0x41, count: 100))
        }
        XCTAssertEqual(TelemetryStore.selectBatch(from: records, limit: 3, maxBytes: 10_000).count, 3)
        XCTAssertEqual(TelemetryStore.selectBatch(from: records, limit: 5, maxBytes: 250).count, 2)
        // One record larger than the budget is still sent.
        XCTAssertEqual(TelemetryStore.selectBatch(from: records, limit: 5, maxBytes: 10).count, 1)
        XCTAssertTrue(TelemetryStore.selectBatch(from: records, limit: 0, maxBytes: 10_000).isEmpty)
    }
}
