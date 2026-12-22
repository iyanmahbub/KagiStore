//
//  AppIconView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import ImageIO

/// Remote app icon with a graceful placeholder.
///
/// The bitmap is decoded off the main actor and downsampled to the
/// displayed size, so a five-hundred-pixel source never costs a
/// five-hundred-pixel row in a scrolling list.
struct AppIconView: View {
    let url: URL?
    var size: CGFloat = 52

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                        .fill(Theme.accent.opacity(0.15))
                    Image(systemName: "app.dashed")
                        .font(.system(size: size * 0.45, weight: .light))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .task(id: url) {
            image = await Self.downsampledIcon(url: url, points: size)
        }
    }

    /// Decodes `url` at roughly three times the point size — enough for
    /// any screen this row is drawn on — and never more.
    private static func downsampledIcon(url: URL?, points: CGFloat) async -> UIImage? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
            !Task.isCancelled
        else {
            return nil
        }

        let maxPixels = Int(points * 3)
        return await Task.detached(priority: .utility) { () -> UIImage? in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let bitmap = CGImageSourceCreateThumbnailAtIndex(
                    source,
                    0,
                    options as CFDictionary)
            else {
                return nil
            }
            return UIImage(cgImage: bitmap)
        }.value
    }
}
