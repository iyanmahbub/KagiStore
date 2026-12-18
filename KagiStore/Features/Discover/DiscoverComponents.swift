import SwiftUI
import KagiStoreKit

/// One app row in the Discover list: icon, name, developer, version.
struct DiscoverAppRow: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: entry.app.iconURL, size: 52)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.app.name)
                    .font(.headline)
                    .lineLimit(1)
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
struct AppIconView: View {
    let url: URL?
    var size: CGFloat = 52

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFill()
            default:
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
    }
}
