import SwiftUI
import UIKit
import ImageIO
import KagiStoreKit

/// One app row in the Discover list: icon, name, developer, version.
struct DiscoverAppRow: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: entry.app.iconURL, size: 52)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(entry.app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if entry.app.featured == true {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.warning)
                            .accessibilityLabel("Featured")
                    }
                }
                if let subtitle = entry.app.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let developer = entry.app.developerName {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let version = entry.newestVersion {
                        Text(version.versionString)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if entry.sources.count > 1 {
                        StatusPill(text: "\(entry.sources.count) sources",
                                   color: Theme.accentSoft)
                    }
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(Theme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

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
        let maxPixels = Int(points * 3)
        return await Task.detached(priority: .utility) { () -> UIImage? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source,
                                                                   0,
                                                                   options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: bitmap)
        }.value
    }
}
