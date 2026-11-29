import AVFoundation
import Foundation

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
