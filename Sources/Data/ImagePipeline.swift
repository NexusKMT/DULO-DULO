import Foundation
#if canImport(UIKit)
import UIKit
import ImageIO

actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(value: Int) {
        self.permits = value
    }

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func signal() {
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume()
        } else {
            permits += 1
        }
    }
}

@MainActor
final class ImagePipeline {
    static let shared = ImagePipeline()

    private static let decodeSemaphore = AsyncSemaphore(value: 2)
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {}


    func loadImage(for url: URL) async -> UIImage? {
        if let pending = inFlight[url] {
            return await pending.value
        }

        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let rawData: Data
            do {
                let request = URLRequest(
                    url: url,
                    cachePolicy: .reloadIgnoringLocalCacheData,
                    timeoutInterval: 15
                )
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      !data.isEmpty else { return nil }
                rawData = data
            } catch {
                return nil
            }

            await ImagePipeline.decodeSemaphore.wait()
            defer {
                Task { await ImagePipeline.decodeSemaphore.signal() }
            }

            return ImagePipeline.decodeAndDownsample(data: rawData)
        }

        inFlight[url] = task
        let image = await task.value
        inFlight.removeValue(forKey: url)

        return image
    }

    nonisolated private static func decodeAndDownsample(data: Data, maxPixelSize: CGFloat = 1920) -> UIImage? {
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
