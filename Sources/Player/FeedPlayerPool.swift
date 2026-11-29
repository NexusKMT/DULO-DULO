import AVFoundation
import Foundation

#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class FeedPlayerPool {
    static let shared = FeedPlayerPool()


    @MainActor
    final class PlayerSlot {
        let player = AVPlayer()

        private(set) var currentStreamId: Int64?
        private(set) var currentPlayUrl: String?

        init() {
            player.automaticallyWaitsToMinimizeStalling = true
            player.preventsDisplaySleepDuringVideoPlayback = true
            player.actionAtItemEnd = .none

            _ = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self = self,
                      let currentItem = self.player.currentItem,
                      (notification.object as? AVPlayerItem) === currentItem else { return }
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    guard let self = self, self.player.timeControlStatus != .paused else { return }
                    self.player.play()
                }
            }
        }

        func isReusable(streamId: Int64, playUrl: String) -> Bool {
            currentStreamId == streamId
                && currentPlayUrl == playUrl
                && player.currentItem != nil
                && player.currentItem?.status != .failed
                && player.error == nil
        }

        func prepare(streamId: Int64, playUrl: String) {
            if isReusable(streamId: streamId, playUrl: playUrl) {
                return
            }

            currentStreamId = streamId
            currentPlayUrl = playUrl
            player.pause()

            guard let url = URL(string: playUrl) else {
                currentStreamId = nil
                currentPlayUrl = nil
                player.replaceCurrentItem(with: nil)
                return
            }

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0

            player.replaceCurrentItem(with: item)
        }

        func play() {
            player.playImmediately(atRate: 1.0)
        }

        func pause() {
            player.pause()
        }
    }


    @MainActor
    final class BgmAudioPlayer {
        private let player = AVPlayer()
        private(set) var currentUrl: String?

        init() {
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .none

            _ = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self = self,
                          let currentItem = self.player.currentItem,
                          (notification.object as? AVPlayerItem) === currentItem,
                          self.player.timeControlStatus != .paused else { return }
                    self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self = self,
                                  self.player.timeControlStatus != .paused else { return }
                            self.player.play()
                        }
                    }
                }
            }
        }

        func play(urlString: String) {
            if currentUrl == urlString && player.currentItem != nil {
                player.play()
                return
            }
            stop()
            guard let url = URL(string: urlString) else { return }
            currentUrl = urlString

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0
            player.replaceCurrentItem(with: item)
            player.play()
        }

        func pause() {
            player.pause()
        }

        func stop() {
            guard currentUrl != nil || player.currentItem != nil else { return }
            player.pause()
            player.replaceCurrentItem(with: nil)
            currentUrl = nil
        }
    }

    let activeSlot = PlayerSlot()
    let bgmPlayer = BgmAudioPlayer()

    private var resignObserver: NSObjectProtocol?

    private init() {
        AudioSessionLifecycle.configureAudioSession()
        #if canImport(UIKit)
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAppResignActive()
            }
        }
        #endif
    }

    func ensurePlaying(slot: PlayerSlot, streamId: Int64) {
        guard slot.currentStreamId == streamId else { return }
        bgmPlayer.stop()
        AudioSessionLifecycle.activateAudioSession()
        slot.play()
    }

    func activateGallery(bgmURL: URL?) {
        activeSlot.pause()
        guard let bgmURL else {
            bgmPlayer.stop()
            AudioSessionLifecycle.deactivateAudioSession()
            return
        }
        AudioSessionLifecycle.activateAudioSession()
        bgmPlayer.play(urlString: bgmURL.absoluteString)
    }

    func handlePageChanged() {
        bgmPlayer.stop()
        activeSlot.pause()
    }

    private func handleAppResignActive() {
        activeSlot.pause()
        bgmPlayer.pause()
        AudioSessionLifecycle.deactivateAudioSession()
    }
}

enum AudioSessionLifecycle {
    private static var isConfigured = false

    static func configureAudioSession() {
        #if canImport(AVFAudio)
        guard !isConfigured else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback)
            isConfigured = true
        } catch {
            NSLog("[AudioSessionLifecycle] Failed to configure AVAudioSession: %@", error.localizedDescription)
        }
        #endif
    }

    static func activateAudioSession() {
        #if canImport(AVFAudio)
        configureAudioSession()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            NSLog("[AudioSessionLifecycle] Failed to activate AVAudioSession: %@", error.localizedDescription)
        }
        #endif
    }

    static func deactivateAudioSession() {
        #if canImport(AVFAudio)
        do {
            try AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        } catch {
            NSLog("[AudioSessionLifecycle] Failed to deactivate AVAudioSession: %@", error.localizedDescription)
        }
        #endif
    }
}
