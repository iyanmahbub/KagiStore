//
//  ClipboardImportPrompt.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The floating pill that offers a copied link, in the store's own voice.
///
/// It floats over the top of the storefront — the way iOS surfaces a
/// "copied" affordance — and it never acts on its own: every path through it is
/// a tap, and dismissing costs one. The pill exists only when a person turned
/// auto-detect on, or when they explicitly pasted into the quick-action menu.
///
/// The three shapes it understands lead to three different actions, so the pill
/// says which one it is: a package is "Import or Sign", a repository is
/// "Add Source", and a deep link is "Open".
@MainActor
struct ClipboardImportPrompt: View {
    let suggestion: ClipboardWatcher.Suggestion
    let watcher: ClipboardWatcher
    let downloads: DownloadStore
    let sources: SourceStore
    let openDeepLink: (URL) -> Void
    /// Called after an action starts, so the shell can dismiss any menu it owns.
    var onAction: (() -> Void)?

    @State private var isWorking = false

    private var link: ClipboardLink { suggestion.link }

    private var host: String {
        link.url.host ?? link.url.scheme ?? ""
    }

    var body: some View {
        HStack(spacing: 12) {
            icon

            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(suggestion.title))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Button(action: performAction) {
                Text(LocalizedStringKey(suggestion.actionTitle))
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Theme.accent, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .accessibilityIdentifier("clipboard.action")

            Button {
                watcher.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("clipboard.dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }

    private var icon: some View {
        Image(systemName: glyph)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(
                LinearGradient(
                    colors: [Theme.accent, Theme.accent.opacity(0.65)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
    }

    private var glyph: String {
        switch link {
        case .package: return "shippingbox.fill"
        case .repository: return "square.stack.3d.up.fill"
        case .deepLink: return "arrow.up.forward.app.fill"
        }
    }

    private var subtitle: String {
        let name = link.url.lastPathComponent
        let trailing = name.isEmpty || name == "/" ? host : "\(host) · \(name)"
        return trailing
    }

    private func performAction() {
        guard let accepted = watcher.readSuggestedLink(for: suggestion) else {
            watcher.dismiss()
            return
        }
        onAction?()
        switch accepted {
        case .package(let url):
            isWorking = true
            let title = url.deletingPathExtension().lastPathComponent
            Task {
                await downloads.enqueueDownload(url: url, title: title)
                isWorking = false
                watcher.dismiss()
            }
        case .repository(let url):
            isWorking = true
            Task {
                await sources.addSource(url: url)
                isWorking = false
                watcher.dismiss()
            }
        case .deepLink(let url):
            openDeepLink(url)
            watcher.dismiss()
        }
    }
}
