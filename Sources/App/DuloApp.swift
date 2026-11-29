import SwiftUI

#if canImport(UIKit)
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    private var backgroundCover: UIView?
    private var coverSequence: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.showBackgroundCover()
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.hideBackgroundCoverAfterDelay()
            }
        )
        return true
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        .portrait
    }

    private func showBackgroundCover() {
        coverSequence &+= 1
        guard let window = keyWindow else { return }
        if let backgroundCover, backgroundCover.superview === window {
            window.bringSubviewToFront(backgroundCover)
            return
        }
        backgroundCover?.removeFromSuperview()
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .black
        cover.isUserInteractionEnabled = false
        window.addSubview(cover)
        backgroundCover = cover
    }

    private func hideBackgroundCoverAfterDelay() {
        coverSequence &+= 1
        let sequence = coverSequence
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.coverSequence == sequence else { return }
            self.backgroundCover?.removeFromSuperview()
            self.backgroundCover = nil
        }
    }

    private var keyWindow: UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return windows.first { $0.isKeyWindow } ?? windows.first
    }
}
#endif

@main
struct DuloApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    @StateObject private var viewModel = FeedViewModel()

    var body: some Scene {
        WindowGroup {
            FeedScreen(viewModel: viewModel)
                .preferredColorScheme(.dark)
        }
    }
}
