import SwiftUI

#if canImport(UIKit)
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .portrait
    }
}
#endif

@main
struct DuloApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    @StateObject private var viewModel = FeedViewModel()

    init() {
        // Must run before LocalMediaProxyServer touches MediaCacheStorage — and
        // before telemetry, whose `session.launch_seq` comes from it.
        ExperimentVariant.bootstrap()
        // Drains what the previous run could not deliver; harmless when the sink
        // is unreachable. Crash reporting is MetricKit's job, not a hand-written
        // signal handler (`docs/TELEMETRY.md` §2).
        TelemetryClient.shared.start()
        TelemetryClient.shared.record(Telemetry.sessionStart(coldStart: ExperimentVariant.launchSeq <= 1))
        PlayerFactory.configureAudioSession()
        LocalMediaProxyServer.shared.start()
        PerformanceMonitor.shared.start()
        #if canImport(MetricKit)
        if #available(iOS 14.0, *) {
            DuloMetricKitSubscriber.shared.start()
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            FeedScreen(viewModel: viewModel)
                .preferredColorScheme(.dark)
        }
    }
}
