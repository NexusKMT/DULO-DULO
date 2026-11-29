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

    private let memoryCache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 60 * 1024 * 1024
        cache.countLimit = 30
        return cache
    }()

    private static let decodeSemaphore = AsyncSemaphore(value: 2)
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.memoryCache.removeAllObjects()
        }
    }


    func cachedImage(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url as NSURL)
    }


    func loadImage(for url: URL) async -> UIImage? {
        if let cached = cachedImage(for: url) {
            return cached
        }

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

        if let image {
            let cost = (image.cgImage?.bytesPerRow ?? Int(image.size.width * 4))
                * (image.cgImage?.height ?? Int(image.size.height))
            memoryCache.setObject(image, forKey: url as NSURL, cost: max(cost, 1))
        }
        return image
    }

    func prefetch(urls: [URL]) {
        for url in urls {
            guard cachedImage(for: url) == nil, inFlight[url] == nil else { continue }
            Task(priority: .utility) {
                _ = await self.loadImage(for: url)
            }
        }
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
