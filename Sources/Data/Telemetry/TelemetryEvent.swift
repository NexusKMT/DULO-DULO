import Foundation

// MARK: - Attribute values

/// The only scalar types that may appear in `attributes`.
///
/// `docs/TELEMETRY.md` §1: int64 travels as a decimal **string**, so a large
/// integer can never be silently rounded by a JSON reader, and every value here
/// has a stable name at the call site — a typo is a compile error, not a column
/// nobody queries.
enum TelemetryAttribute: Equatable, Hashable {
    case string(String)
    /// `Int` is 64-bit on every platform Dulo ships to; it is encoded as a
    /// decimal string so no reader can round it.
    case int(Int)
    case double(Double)
    case bool(Bool)

    init(_ value: String) { self = .string(value) }
    init(_ value: Int) { self = .int(value) }
    init(_ value: Bool) { self = .bool(value) }
    init(_ value: Double) { self = .double(value) }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .int(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

extension TelemetryAttribute: Encodable {
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(String(value))
        case .double(let value):
            // Non-finite doubles are not JSON; a measurement bug must not make
            // the whole event unencodable.
            try container.encode(value.isFinite ? value : 0)
        case .bool(let value):
            try container.encode(value)
        }
    }
}

// MARK: - Resource and scope

/// The process-wide half of the record: who is reporting (§1 `resource`).
/// Snapshotted once, because none of it changes while the app runs.
struct TelemetryResource: Equatable {
    let serviceName: String
    let serviceVersion: String
    let osName: String
    let osVersion: String
    let deviceModel: String

    static let current = TelemetryResource(
        serviceName: "dev.dulo.player",
        serviceVersion: AppVersion.displayString,
        osName: platformName,
        osVersion: operatingSystemVersion,
        deviceModel: AppVersion.deviceModelIdentifier
    )

    static var platformName: String {
        #if os(iOS)
        return "ios"
        #elseif os(macOS)
        return "macos"
        #else
        return "unknown"
        #endif
    }

    static var operatingSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    /// Dotted keys are mandated by the OTel resource conventions, so they are
    /// written one by one instead of being renamed to fit a coding key enum.
    var fields: [(String, String)] {
        [
            ("service.name", serviceName),
            ("service.version", serviceVersion),
            ("os.name", osName),
            ("os.version", osVersion),
            ("device.model", deviceModel)
        ]
    }
}

/// The instrumentation library that produced the record. Its `version` is the
/// schema anchor: MODEL-REVISION-ADDITION (§3).
struct TelemetryScope: Equatable {
    let name: String
    let version: String

    /// Bump only when a field is added (ADDITION) or an existing field changes
    /// meaning (MODEL/REVISION); consumers ignore what they do not know.
    static let current = TelemetryScope(name: "dulo.telemetry", version: "1-0-1")
}

/// Per-launch correlation. `id` groups one run; `launch_seq` tells a first
/// install apart from a returning device without a device identifier.
struct TelemetrySessionContext: Equatable {
    let id: String
    let launchSeq: Int

    static let current = TelemetrySessionContext(
        id: UUID().uuidString,
        launchSeq: ExperimentVariant.launchSeq
    )
}

// MARK: - Event

/// One line of the sink: an OTel **Event**, which the spec defines as a
/// LogRecord carrying `eventName` (§1). No `severityText`, no free-form keys.
struct TelemetryEvent: Equatable {
    /// OTel severity numbers. `warn`/`error` are the only ones Dulo emits for
    /// failures; the two below `info` exist so a temporary debug event does not
    /// invent a new scale.
    enum Severity: Int {
        case trace = 1
        case debug = 5
        case info = 9
        case warn = 13
        case error = 17
    }

    /// `event_id` is the idempotency key of the at-least-once delivery: the sink
    /// dedupes on it (§5).
    let eventID: String
    let eventName: String
    let severity: Severity
    let attributes: [String: TelemetryAttribute]
    /// Human-readable detail only (a MetricKit blob, an OS message). Never a
    /// queryable dimension.
    let body: String?
    let timeUnixNano: String
    let observedTimeUnixNano: String
    let resource: TelemetryResource
    let scope: TelemetryScope
    let session: TelemetrySessionContext

    init(
        eventName: String,
        severity: Severity,
        attributes: [String: TelemetryAttribute] = [:],
        body: String? = nil,
        timestamp: Date = Date(),
        resource: TelemetryResource = .current,
        scope: TelemetryScope = .current,
        session: TelemetrySessionContext = .current,
        eventID: String = UUID().uuidString
    ) {
        self.eventID = eventID
        self.eventName = eventName
        self.severity = severity
        self.attributes = attributes
        self.body = body
        let nanos = TelemetryEvent.nanoseconds(since1970: timestamp)
        self.timeUnixNano = nanos
        self.observedTimeUnixNano = nanos
        self.resource = resource
        self.scope = scope
        self.session = session
    }

    /// Epoch nanoseconds as a decimal string, computed in one place so every
    /// event agrees on rounding.
    static func nanoseconds(since1970 date: Date) -> String {
        let value = (date.timeIntervalSince1970 * 1_000_000_000).rounded()
        guard value.isFinite, value >= 0 else { return "0" }
        return String(UInt64(value))
    }

    func attribute(_ key: String) -> TelemetryAttribute? {
        attributes[key]
    }

    /// Sorted keys keep the wire format deterministic, which is what makes the
    /// tests assert on bytes instead of on dictionaries.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    func encodedLine() throws -> Data {
        try Self.makeEncoder().encode(self)
    }
}

extension TelemetryEvent: Encodable {
    private enum CodingKeys: String, CodingKey {
        case eventID = "event_id"
        case eventName
        case severityNumber
        case attributes
        case body
        case timeUnixNano
        case observedTimeUnixNano
        case resource
        case scope
        case session
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(eventID, forKey: .eventID)
        try container.encode(eventName, forKey: .eventName)
        try container.encode(severity.rawValue, forKey: .severityNumber)
        try container.encode(timeUnixNano, forKey: .timeUnixNano)
        try container.encode(observedTimeUnixNano, forKey: .observedTimeUnixNano)
        if let body, !body.isEmpty {
            try container.encode(body, forKey: .body)
        }

        var attributesContainer = container.nestedContainer(
            keyedBy: TelemetryCodingKey.self,
            forKey: .attributes
        )
        for key in attributes.keys.sorted() {
            try attributesContainer.encode(attributes[key], forKey: TelemetryCodingKey(key))
        }

        var resourceContainer = container.nestedContainer(
            keyedBy: TelemetryCodingKey.self,
            forKey: .resource
        )
        for (key, value) in resource.fields {
            try resourceContainer.encode(value, forKey: TelemetryCodingKey(key))
        }

        var scopeContainer = container.nestedContainer(
            keyedBy: TelemetryCodingKey.self,
            forKey: .scope
        )
        try scopeContainer.encode(scope.name, forKey: TelemetryCodingKey("name"))
        try scopeContainer.encode(scope.version, forKey: TelemetryCodingKey("version"))

        var sessionContainer = container.nestedContainer(
            keyedBy: TelemetryCodingKey.self,
            forKey: .session
        )
        try sessionContainer.encode(session.id, forKey: TelemetryCodingKey("id"))
        try sessionContainer.encode(session.launchSeq, forKey: TelemetryCodingKey("launch_seq"))
    }
}

/// Lets the encoder emit dotted resource keys and arbitrary attribute names.
struct TelemetryCodingKey: CodingKey {
    let stringValue: String

    init(_ stringValue: String) {
        self.stringValue = stringValue
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    var intValue: Int? { nil }

    init?(intValue: Int) { nil }
}
