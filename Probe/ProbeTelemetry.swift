import Foundation

final class ProbeTelemetry {
    static let shared = ProbeTelemetry()

    private let endpoint = URL(string: "http://192.168.2.6:8099/probe")!
    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 5
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func emit(_ event: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(event),
              let body = try? JSONSerialization.data(withJSONObject: event) else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        Task.detached { [session] in
            _ = try? await session.data(for: request)
        }
    }
}
