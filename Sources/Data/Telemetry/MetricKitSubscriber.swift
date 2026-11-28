import Foundation

#if os(iOS) && canImport(MetricKit)
import MetricKit

/// The OS-owned half of the telemetry story (`docs/TELEMETRY.md` §2): crashes,
/// hangs, watchdog kills, launch/energy/hitch aggregates. Dulo does **not** write
/// its own crash path — MetricKit already has the data, it survives a jetsam kill,
/// and an async-signal-safe writer in the exception handler only ever produced
/// truncated stacks.
///
/// Payloads are Apple's JSON and travel verbatim in the record's `body`; only
/// "what arrived, how big, was it cut" becomes an attribute, because Apple
/// changes those objects without notice.
@available(iOS 14.0, *)
final class DuloMetricKitSubscriber: NSObject, MXMetricManagerSubscriber {
    static let shared = DuloMetricKitSubscriber()

    private override init() {
        super.init()
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    func stop() {
        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            emit(payload.jsonRepresentation(), kind: "metric")
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            emit(payload.jsonRepresentation(), kind: "diagnostic")
        }
    }

    private func emit(_ json: Data, kind: String) {
        guard let string = String(data: json, encoding: .utf8) else { return }
        TelemetryClient.shared.record(Telemetry.metricKitReport(kind: kind, payloadJSON: string))
    }
}
#endif
