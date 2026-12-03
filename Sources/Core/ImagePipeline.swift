import Foundation
#if canImport(UIKit)
import UIKit
import ImageIO

@MainActor
final class ImagePipeline {
    static let shared = ImagePipeline()

    private init() {}


    func loadImage(for url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let rawData: Data
            do {
                let request = URLRequest(
                    url: url,
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: 15
                )
                let (data, response) = try await URLSession.shared.data(
                    for: request,
                    delegate: StatsNetworkDelegate.shared
                )
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      !data.isEmpty else { return nil }
                rawData = data
            } catch {
                return nil
            }

            return ImagePipeline.decodeAndDownsample(data: rawData, maxPixelSize: maxPixelSize)
        }

        return await task.value
    }

    nonisolated private static func decodeAndDownsample(data: Data, maxPixelSize: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return nil
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
#endif
