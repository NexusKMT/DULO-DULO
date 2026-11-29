import AVFoundation
import Foundation

@MainActor
final class FeedPlayerPool {
    static let shared = FeedPlayerPool()


    @MainActor
    final class PlayerSlot {
        let player = AVPlayer()

        private(set) var currentStreamId: Int64?
        private(set) var currentVideoId: String?
        private(set) var currentPlayUrl: String?

        func setMuted(_ muted: Bool) {
            player.isMuted = muted
            player.volume = muted ? 0.0 : 1.0
        }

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

        func prepare(
            streamId: Int64,
            videoId: String,
            playUrl: String,
            isMuted: Bool = false,
            autoplay: Bool,
            disableAudioTracks: Bool = false
        ) {
            let effectiveMuted = isMuted || disableAudioTracks
            setMuted(effectiveMuted)

            if isReusable(streamId: streamId, playUrl: playUrl) {
                if autoplay {
                    player.play()
                } else {
                    player.pause()
                }
                return
            }

            clear()
            currentStreamId = streamId
            currentVideoId = videoId
            currentPlayUrl = playUrl

            guard let url = URL(string: playUrl) else { return }

            let asset = AVURLAsset(url: url)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = 2.0

            if disableAudioTracks {
                for track in item.tracks where track.assetTrack?.mediaType == .audio {
                    track.isEnabled = false
                }
            }

            player.replaceCurrentItem(with: item)

            if autoplay {
                player.play()
            } else {
                player.pause()
            }
        }

        func play() {
            player.playImmediately(atRate: 1.0)
        }

        func pause() {
            player.pause()
        }

        func clear() {
            currentStreamId = nil
            currentVideoId = nil
            currentPlayUrl = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }


    @MainActor
    final class BgmAudioPlayer {
        private let player = AVPlayer()
        private(set) var currentUrl: String?

        var shouldLoop: (() -> Bool)?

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
                          (notification.object as? AVPlayerItem) === currentItem else { return }
                    guard self.shouldLoop?() == true,
                          self.player.timeControlStatus != .paused else { return }
                    self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self = self,
                                  self.shouldLoop?() == true,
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
    let standbySlot = PlayerSlot()
    let bgmPlayer = BgmAudioPlayer()

    private(set) weak var currentPlayingSlot: PlayerSlot?

    private(set) var audioFocus = AudioFocusState()

    var audioOwner: AudioOwner { audioFocus.owner }
    var shouldPlayAudio: Bool { audioFocus.shouldPlay }

    func acquireSlot(for streamId: Int64, visibleStreamIds: Set<Int64>) -> PlayerSlot {
        if activeSlot.currentStreamId == streamId { return activeSlot }
        if standbySlot.currentStreamId == streamId { return standbySlot }

        let activeInUse = activeSlot.currentStreamId.map { visibleStreamIds.contains($0) } ?? false

        if !activeInUse {
            return activeSlot
        }
        return standbySlot
    }

    func ensurePlaying(slot: PlayerSlot, streamId: Int64) {
        if audioFocus.owner == .video(streamId: streamId), audioFocus.shouldPlay {
            if currentPlayingSlot === slot {
                if slot.player.timeControlStatus == .paused {
                    slot.play()
                }
                return
            }
            if slot === activeSlot {
                standbySlot.pause()
            } else {
                activeSlot.pause()
            }
            currentPlayingSlot = slot
            slot.play()
            return
        }
        applyAudio(.activateVideo(streamId: streamId), preferredSlot: slot)
    }

    func activateGallery(streamId: Int64, bgmURL: URL?) {
        applyAudio(.activateGallery(streamId: streamId, bgmURL: bgmURL))
    }

    func slot(for streamId: Int64) -> PlayerSlot? {
        if activeSlot.currentStreamId == streamId { return activeSlot }
        if standbySlot.currentStreamId == streamId { return standbySlot }
        return nil
    }

    private init() {
        #if canImport(AVFAudio)
        AudioSessionLifecycle.configureAudioSession()
        #endif
        bgmPlayer.shouldLoop = { [weak self] in
            guard let self else { return false }
            guard case .gallery = self.audioFocus.owner else { return false }
            return self.audioFocus.shouldPlay
        }
        _ = PlaybackInterruptionCoordinator.shared
    }


    private func applyAudio(
        _ event: AudioFocusEvent,
        preferredSlot: PlayerSlot? = nil
    ) {
        let effects = AudioFocusReducer.reduce(state: &audioFocus, event: event)
        for effect in effects {
            performAudio(effect, preferredSlot: preferredSlot)
        }
    }

    private func performAudio(
        _ effect: AudioFocusEffect,
        preferredSlot: PlayerSlot? = nil
    ) {
        switch effect {
        case .activateSession:
            AudioSessionLifecycle.activateAudioSession()

        case .deactivateSession:
            AudioSessionLifecycle.deactivateAudioSession()

        case .playVideo(let streamId):
            guard audioFocus.owner == .video(streamId: streamId) else { return }
            guard let slot = slot(for: streamId) ?? preferredSlot else { return }
            if slot === activeSlot {
                standbySlot.pause()
            } else {
                activeSlot.pause()
            }
            currentPlayingSlot = slot
            slot.play()

        case .pauseVideo:
            activeSlot.pause()
            standbySlot.pause()
            currentPlayingSlot = nil

        case .playBGM(let streamId, let url):
            guard case .gallery(let ownerStreamId, _) = audioFocus.owner,
                  ownerStreamId == streamId else { return }
            currentPlayingSlot = nil
            activeSlot.pause()
            standbySlot.pause()
            bgmPlayer.play(urlString: url.absoluteString)

        case .pauseBGM:
            bgmPlayer.pause()

        case .stopBGM:
            bgmPlayer.stop()
        }
    }


    func handlePageChanged() {
        applyAudio(.pageChanged)
    }

    func handleAppResignActive() {
        applyAudio(.sceneInactive)
    }

    func handleForegroundEntered() {
        applyAudio(.foregroundEntered)
    }

    func handleAppBecomeActive() {
        #if canImport(AVFAudio)
        AudioSessionLifecycle.configureAudioSession()
        #endif
        applyAudio(.sceneActive)
        healVideoAfterForeground()
    }

    func handleAudioInterruptionBegan() {
        applyAudio(.interruptionBegan)
    }

    func handleAudioInterruptionEnded(shouldResume: Bool) {
        applyAudio(.interruptionEnded(shouldResume: shouldResume))
        if shouldResume {
            healVideoAfterForeground()
        }
    }

    func handleAudioRouteLost() {
        applyAudio(.routeLost)
    }

    func handleAudioRouteAvailable() {
        applyAudio(.routeAvailable)
        if audioFocus.shouldPlay {
            healVideoAfterForeground()
        }
    }

    private func healVideoAfterForeground() {
        guard case .video(let streamId) = audioFocus.owner,
              let slot = slot(for: streamId) else {
            healFailedVideo(activeSlot)
            healFailedVideo(standbySlot)
            return
        }

        let autoplay = audioFocus.shouldPlay
        if slot.player.currentItem?.status == .failed || slot.player.error != nil {
            if let sId = slot.currentStreamId,
               let vId = slot.currentVideoId,
               let url = slot.currentPlayUrl {
                slot.prepare(
                    streamId: sId,
                    videoId: vId,
                    playUrl: url,
                    autoplay: autoplay
                )
            }
        } else if autoplay {
            slot.play()
        }

        healFailedVideo(slot === activeSlot ? standbySlot : activeSlot)
    }

    private func healFailedVideo(_ slot: PlayerSlot) {
        guard slot.player.currentItem?.status == .failed || slot.player.error != nil else {
            return
        }
        guard let streamId = slot.currentStreamId,
              let videoId = slot.currentVideoId,
              let url = slot.currentPlayUrl else { return }
        slot.prepare(
            streamId: streamId,
            videoId: videoId,
            playUrl: url,
            autoplay: false
        )
    }

    func resetAudioFocusForTesting() {
        audioFocus = AudioFocusState()
        activeSlot.clear()
        standbySlot.clear()
        bgmPlayer.stop()
        currentPlayingSlot = nil
    }
}
