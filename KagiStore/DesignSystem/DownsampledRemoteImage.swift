// Copyright (c) KagiStore. All rights reserved.

import Foundation
import ImageIO
import SwiftUI
import UIKit

/// Fetches and decodes remote artwork at its rendered pixel size, with a bounded in-memory cache.
struct DownsampledRemoteImage<Content: View>: View {
    let url: URL?
    let pixelSize: CGSize
    let content: (UIImage?) -> Content
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    init(url: URL?, pixelSize: CGSize, @ViewBuilder content: @escaping (UIImage?) -> Content) {
        self.url = url
        self.pixelSize = pixelSize
        self.content = content
    }

    private var targetPixels: CGSize {
        CGSize(
            width: max(1, pixelSize.width * displayScale),
            height: max(1, pixelSize.height * displayScale)
        )
    }

    private var cacheKey: String {
        "\(url?.absoluteString ?? "missing")#\(Int(targetPixels.width))x\(Int(targetPixels.height))"
    }

    var body: some View {
        content(image)
            .task(id: cacheKey) {
                image = nil
                guard let url else { return }
                if let cached = DownsampledArtworkCache.shared.image(for: cacheKey) {
                    image = cached
                    return
                }
                do {
                    let (data, response) = try await URLSession.shared.data(from: url)
                    if let response = response as? HTTPURLResponse,
                       !(200..<300).contains(response.statusCode) { return }
                    guard !Task.isCancelled else { return }
                    let requestedSize = targetPixels
                    let decodeTask = Task.detached(priority: .utility) {
                        DownsampledArtworkDecoder.decode(data: data, targetPixels: requestedSize)
                    }
                    let decoded = await withTaskCancellationHandler {
                        await decodeTask.value
                    } onCancel: {
                        decodeTask.cancel()
                    }
                    guard !Task.isCancelled, let decoded else { return }
                    let result = UIImage(cgImage: decoded)
                    DownsampledArtworkCache.shared.insert(result, for: cacheKey)
                    image = result
                } catch {
                    // Keep the caller's established placeholder for both loading and failure.
                }
            }
    }
}

private enum DownsampledArtworkDecoder {
    static func decode(data: Data, targetPixels: CGSize) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let maximumDimension = Int(max(targetPixels.width, targetPixels.height).rounded(.up))
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }
}

@MainActor
private final class DownsampledArtworkCache {
    static let shared = DownsampledArtworkCache()

    private let images = NSCache<NSString, UIImage>()

    private init() {
        images.totalCostLimit = 64 * 1_024 * 1_024
        images.countLimit = 512
    }

    func image(for key: String) -> UIImage? {
        images.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, for key: String) {
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(image, forKey: key as NSString, cost: cost)
    }
}
