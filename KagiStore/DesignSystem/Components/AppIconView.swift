//
//  AppIconView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import KagiStoreKit
import ImageIO

/// Bounded remote icon host. A UIKit image view avoids building a second
/// SwiftUI image/layout subtree inside each virtualized catalog row. Source
/// bytes are fetched asynchronously and downsampled away from the main actor.
struct AppIconView: View {
    let url: URL?
    var size: CGFloat = 52

    var body: some View {
        AppIconImageRepresentable(url: url, size: size, contentMode: .scaleAspectFill)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

struct AppScreenshotView: View {
    let url: URL
    var width: CGFloat = 190
    var height: CGFloat = 320

    var body: some View {
        AppIconImageRepresentable(
            url: url,
            size: max(width, height),
            contentMode: .scaleAspectFit)
            .frame(width: width, height: height)
            .background(Color.black.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Publisher-supplied artwork. Failure leaves a transparent host so the
/// editorial surface can retain its themed fallback and foreground app icon.
struct AppArtworkView: View {
    let url: URL
    var maxPixelSize: CGFloat = 720

    var body: some View {
        AppIconImageRepresentable(
            url: url, size: maxPixelSize, contentMode: .scaleAspectFill,
            showsPlaceholder: false, pixelSize: Int(maxPixelSize))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }
}

private struct AppIconImageRepresentable: UIViewRepresentable {
    let url: URL?
    let size: CGFloat
    let contentMode: UIView.ContentMode
    var showsPlaceholder = true
    var pixelSize: Int? = nil

    func makeUIView(context: Context) -> AppIconImageHostView {
        AppIconImageHostView(frame: .zero)
    }

    func updateUIView(_ view: AppIconImageHostView, context: Context) {
        view.configure(
            url: url, points: size, contentMode: contentMode,
            showsPlaceholder: showsPlaceholder, pixelSize: pixelSize)
    }

    static func dismantleUIView(_ view: AppIconImageHostView, coordinator: ()) {
        view.cancelLoading()
    }
}

@MainActor
private final class AppIconImageHostView: UIImageView {
    private static let http: HTTPClient = URLSessionHTTPClient()
    private var representedURL: URL?
    private var representedPixelSize = 0
    private var representedContentMode: UIView.ContentMode = .scaleAspectFill
    private var representedShowsPlaceholder = true
    private var hasLoadedImage = false
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    private func configureDefaults() {
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
    }

    func configure(
        url: URL?, points: CGFloat, contentMode: UIView.ContentMode,
        showsPlaceholder: Bool, pixelSize requestedPixelSize: Int?
    ) {
        let pixelSize = max(1, requestedPixelSize ?? Int(points * 3))
        backgroundColor = showsPlaceholder ? UIColor(Theme.accent.opacity(0.12)) : .clear
        guard representedURL != url || representedPixelSize != pixelSize
            || representedContentMode != contentMode || representedShowsPlaceholder != showsPlaceholder
        else {
            if showsPlaceholder && !hasLoadedImage { image = Self.placeholder }
            return
        }
        representedURL = url
        representedPixelSize = pixelSize
        representedContentMode = contentMode
        representedShowsPlaceholder = showsPlaceholder
        self.contentMode = contentMode
        hasLoadedImage = false
        loadTask?.cancel()
        image = showsPlaceholder ? Self.placeholder : nil
        guard let url else { return }

        loadTask = Task { [weak self] in
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.cachePolicy = .returnCacheDataElseLoad
            guard let (data, response) = try? await Self.http.data(for: request, maximumSize: 8 * 1_024 * 1_024),
                (200..<300).contains(response.statusCode),
                !Task.isCancelled
            else {
                return
            }

            let bitmap = await Task.detached(priority: .utility) {
                Self.downsample(data: data, maxPixelSize: pixelSize)
            }.value
            guard !Task.isCancelled, self?.representedURL == url,
                self?.representedPixelSize == pixelSize
            else {
                return
            }
            self?.hasLoadedImage = bitmap != nil
            self?.image = bitmap.map(UIImage.init(cgImage:)) ?? (showsPlaceholder ? Self.placeholder : nil)
        }
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
    }

    private static var placeholder: UIImage? {
        UIImage(systemName: "app.dashed")?.withTintColor(
            UIColor(Theme.accent),
            renderingMode: .alwaysOriginal)
    }

    nonisolated private static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let bitmap = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                options as CFDictionary)
        else {
            return nil
        }
        return bitmap
    }
}
