import Foundation
#if canImport(AVFAudio)
import AVFAudio
#endif
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class PlaybackInterruptionCoordinator {
    static let shared = PlaybackInterruptionCoordinator()

    init() {
        setupObservers()
    }


    private func setupObservers() {
        #if canImport(UIKit)
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppResignActive()
            }
        }

        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppBecomeActive()
            }
        }

        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppWillEnterForeground()
            }
        }
        #endif

        #if canImport(AVFAudio)
        _ = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleAudioInterruption(notification: notification)
            }
        }

        _ = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleAudioRouteChange(notification: notification)
            }
        }
        #endif
    }


    func handleAppResignActive() {
        FeedPlayerPool.shared.handleAppResignActive()
    }

    func handleAppWillEnterForeground() {
        FeedPlayerPool.shared.handleForegroundEntered()
    }

    func handleAppBecomeActive() {
        FeedPlayerPool.shared.handleAppBecomeActive()
    }

    #if canImport(AVFAudio)
    func handleAudioInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt else {
            return
        }

        let reasonValue = userInfo[AVAudioSessionInterruptionReasonKey] as? UInt
        let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        guard let event = AudioSessionEventMapper.interruptionEvent(
            type: typeValue,
            reason: reasonValue,
            options: optionsValue
        ) else {
            return
        }

        switch event {
        case .interruptionBegan:
            FeedPlayerPool.shared.handleAudioInterruptionBegan()

        case .interruptionEnded(let shouldResume):
            FeedPlayerPool.shared.handleAudioInterruptionEnded(shouldResume: shouldResume)

        default:
            break
        }
    }

    func handleAudioRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let event = AudioSessionEventMapper.routeChangeEvent(reason: reasonValue) else {
            return
        }

        switch event {
        case .routeLost:
            FeedPlayerPool.shared.handleAudioRouteLost()

        case .routeAvailable:
            FeedPlayerPool.shared.handleAudioRouteAvailable()

        default:
            break
        }
    }
    #endif
}
