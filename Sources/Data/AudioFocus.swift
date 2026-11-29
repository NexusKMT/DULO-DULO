import Foundation

enum AudioOwner: Equatable {
    case idle
    case video(streamId: Int64)
    case gallery(streamId: Int64, bgmURL: URL?)
}

enum AudioPauseReason: Hashable {
    case sceneInactive
    case interruption
    case routeChange
}

struct AudioFocusState: Equatable {
    var owner: AudioOwner
    var pauseReasons: Set<AudioPauseReason>

    init(
        owner: AudioOwner = .idle,
        pauseReasons: Set<AudioPauseReason> = []
    ) {
        self.owner = owner
        self.pauseReasons = pauseReasons
    }

    var shouldPlay: Bool {
        owner != .idle && pauseReasons.isEmpty
    }
}

enum AudioFocusEvent: Equatable {
    case activateVideo(streamId: Int64)
    case activateGallery(streamId: Int64, bgmURL: URL?)
    case pageChanged
    case sceneInactive
    case sceneActive
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case routeLost
    case routeAvailable
    case foregroundEntered
}

enum AudioFocusEffect: Equatable {
    case activateSession
    case deactivateSession
    case playVideo(streamId: Int64)
    case pauseVideo
    case playBGM(streamId: Int64, url: URL)
    case pauseBGM
    case stopBGM
}

enum AudioFocusReducer {
    static func reduce(
        state: inout AudioFocusState,
        event: AudioFocusEvent
    ) -> [AudioFocusEffect] {
        switch event {
        case .activateVideo(let streamId):
            state.owner = AudioOwner.video(streamId: streamId)
            return reconcile(state)

        case .activateGallery(let streamId, let bgmURL):
            let newOwner = AudioOwner.gallery(streamId: streamId, bgmURL: bgmURL)
            let ownerChanged = state.owner != newOwner
            if ownerChanged {
                state.owner = newOwner
            }
            var effects: [AudioFocusEffect] = ownerChanged ? [.stopBGM] : []
            effects.append(contentsOf: reconcile(state))
            return effects

        case .pageChanged:
            state.owner = .idle
            state.pauseReasons.remove(.interruption)
            state.pauseReasons.remove(.routeChange)
            return [.stopBGM, .pauseVideo]

        case .sceneInactive:
            state.pauseReasons.insert(.sceneInactive)
            return pauseEffects(for: state.owner) + [.deactivateSession]

        case .sceneActive:
            state.pauseReasons.remove(.sceneInactive)
            return reconcile(state)

        case .interruptionBegan:
            state.pauseReasons.insert(.interruption)
            return pauseEffects(for: state.owner)

        case .interruptionEnded(let shouldResume):
            if shouldResume {
                state.pauseReasons.remove(.interruption)
                return reconcile(state)
            }
            return pauseEffects(for: state.owner) + [.deactivateSession]

        case .routeLost:
            state.pauseReasons.insert(.routeChange)
            return pauseEffects(for: state.owner) + [.deactivateSession]

        case .routeAvailable:
            state.pauseReasons.remove(.routeChange)
            return reconcile(state)

        case .foregroundEntered:
            state.pauseReasons.remove(.interruption)
            state.pauseReasons.remove(.routeChange)
            return reconcile(state)
        }
    }

    private static func reconcile(_ state: AudioFocusState) -> [AudioFocusEffect] {
        guard state.shouldPlay else {
            return pauseEffects(for: state.owner)
        }

        switch state.owner {
        case .idle:
            return [.pauseVideo, .stopBGM, .deactivateSession]

        case .video(let streamId):
            return [.stopBGM, .activateSession, .playVideo(streamId: streamId)]

        case .gallery(let streamId, let bgmURL):
            guard let bgmURL else {
                return [.pauseVideo, .stopBGM, .deactivateSession]
            }
            return [.pauseVideo, .activateSession, .playBGM(streamId: streamId, url: bgmURL)]
        }
    }

    private static func pauseEffects(for owner: AudioOwner) -> [AudioFocusEffect] {
        switch owner {
        case .idle:
            return [.pauseVideo, .stopBGM]
        case .video:
            return [.stopBGM, .pauseVideo]
        case .gallery(_, let bgmURL):
            return [.pauseVideo, bgmURL == nil ? .stopBGM : .pauseBGM]
        }
    }
}
