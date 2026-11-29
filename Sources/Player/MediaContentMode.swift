import AVFoundation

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
