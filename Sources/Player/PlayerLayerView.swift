import AVFoundation
import SwiftUI

#if canImport(UIKit)
import UIKit

public final class PlayerLayerContainer: UIView {
    override public class var layerClass: AnyClass { AVPlayerLayer.self }
    public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    public var onReadyForDisplay: (() -> Void)?
    private var readyObserver: NSKeyValueObservation?

    override public init(frame: CGRect) {
        super.init(frame: frame)
        setupLayer()
    }

    required public init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayer()
    }

    /// `resizeAspectFill` draws past its own bounds, so the layer clips itself
    /// exactly when the fill policy applies. Every other mode stays unclipped to
    /// keep the current transition behaviour.
    public func updateClipping(for gravity: AVLayerVideoGravity) {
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
        // Strip out implicit CALayer animations to prevent 250ms stretch or morph bugs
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

    override public func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    override public func didMoveToWindow() {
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
