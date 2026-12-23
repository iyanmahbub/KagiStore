//
//  ClipboardImportPrompt.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// A global, opt-in prompt. The clipboard watcher never starts a transfer itself.
@MainActor
struct ClipboardImportPrompt: View {
    let suggestion: ClipboardWatcher.Suggestion
    let watcher: ClipboardWatcher
    let downloads: DownloadStore

    var body: some View {
        if case .ipaArchive(let url) = suggestion.payload {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Import this IPA?")
                        .font(.subheadline.weight(.semibold))
                    Text(url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button("Import") {
                            guard case .ipaArchive(let acceptedURL)? = watcher.readSuggestedURL(for: suggestion) else {
                                watcher.dismiss()
                                return
                            }
                            let title = acceptedURL.deletingPathExtension().lastPathComponent
                            Task {
                                await downloads.enqueueDownload(url: acceptedURL, title: title)
                            }
                            watcher.dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Button("Dismiss") { watcher.dismiss() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1))
            }
            .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
        }
    }
}
