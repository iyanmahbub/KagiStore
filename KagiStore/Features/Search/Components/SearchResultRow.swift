// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI
import UIKit

/// Compact result row for indexed catalog, Library, tweak, and editorial matches.
struct SearchResultRow: View {
    let result: SearchFeature.Result
    var showsDeveloperName = true

    var body: some View {
        HStack(spacing: 11) {
            artwork
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(result.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if result.sourceCount > 1 {
                        Text("\(result.sourceCount) sources")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }
                }
                if showsDeveloperName, let developerName = result.developerName, !developerName.isEmpty {
                    Text(developerName)
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                }
                Text(result.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                metadata
                badges
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var artwork: some View {
        if let iconURL = result.iconURL {
            DownsampledRemoteImage(url: iconURL, pixelSize: CGSize(width: 46, height: 46)) { image in
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: result.symbol)
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.tint.opacity(0.12))
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            Image(systemName: result.symbol)
                .font(.headline)
                .foregroundStyle(.tint)
                .frame(width: 46, height: 46)
                .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    @ViewBuilder
    private var metadata: some View {
        HStack(spacing: 8) {
            if let version = result.version, !version.isEmpty {
                Text("v\(version)")
            }
            if let updatedAt = result.updatedAt {
                Text("Updated \(updatedAt, style: .relative)")
            }
            if let size = result.fileSizeBytes, size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 6) {
            if result.isInLibrary {
                badge("In Library", symbol: "checkmark.circle.fill", color: .green)
            }
            if result.isFreeAccountCompatible == true {
                badge("Free Apple ID Ready", symbol: "person.badge.checkmark", color: .blue)
            }
            if result.isTweaked == true {
                badge("Tweaked", symbol: "slider.horizontal.3", color: .orange)
            } else if result.isTweaked == false, result.kind == .catalogApp {
                badge("Stock", symbol: "checkmark.seal", color: .secondary)
            }
        }
    }

    private func badge(_ title: String, symbol: String, color: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
    }
}
