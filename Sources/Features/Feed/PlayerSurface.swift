import AVFoundation
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

enum MediaContentMode: Equatable {
    case fill
    case fit

    static func resolve(aspectRatio: Double?) -> MediaContentMode {
        guard let aspectRatio, aspectRatio.isFinite, aspectRatio > 0 else {
            return .fit
        }
        return aspectRatio < 1 ? .fill : .fit
    }

    var videoGravity: AVLayerVideoGravity {
        self == .fill ? .resizeAspectFill : .resizeAspect
    }

    var clipsContent: Bool { self == .fill }

    #if canImport(UIKit)
    var imageContentMode: UIImageView.ContentMode {
        self == .fill ? .scaleAspectFill : .scaleAspectFit
    }
    #endif
}

#if canImport(UIKit)
final class PlayerLayerContainer: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var onReadyForDisplay: (() -> Void)?
    private var readyObserver: NSKeyValueObservation?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayer()
    }

    func updateClipping(for gravity: AVLayerVideoGravity) {
        let shouldClip = gravity == .resizeAspectFill
        guard layer.masksToBounds != shouldClip else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.masksToBounds = shouldClip
        CATransaction.commit()
    }

    deinit {
        readyObserver?.invalidate()
    }

    private func setupLayer() {
        backgroundColor = .black
        isOpaque = true
        layer.isOpaque = true
        layer.backgroundColor = UIColor.black.cgColor
        layer.masksToBounds = false
        playerLayer.actions = [
            "contents": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "opacity": NSNull(),
            "sublayers": NSNull()
        ]

        readyObserver = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            if layer.isReadyForDisplay {
                Task { @MainActor [weak self] in
                    self?.onReadyForDisplay?()
                }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}
#endif
