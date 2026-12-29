//
//  ClipboardPasteButton.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// A paste control that reads the pasteboard only when it is tapped.
///
/// Every URL field in the store has one, because the alternative — watching the
/// clipboard in the background — costs a paste banner on launch for a link most
/// people never copy. Here the read is the tap: nothing is inspected while the
/// sheet is on screen, and what comes back goes through the same
/// `ClipboardLink` classifier the automatic watcher uses, so a wrong kind of
/// link is rejected in the field rather than accepted and failed later.
///
/// `UIPasteboard` is used directly rather than `PasteButton` because the value
/// has to land in an existing `@State` string that the sheet validates on save,
/// and because the read must not happen unless this control is the thing the
/// finger landed on.
struct ClipboardPasteButton: View {
    /// Called with clipboard text that classified successfully.
    let onPaste: (ClipboardLink) -> Void
    var accessibilityIdentifier: String = "clipboard.paste"
    /// Called with a human-readable reason when the clipboard holds nothing usable.
    var onFailure: ((String) -> Void)?

    var body: some View {
        Button(action: paste) {
            Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(Theme.accent)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func paste() {
        let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let text, !text.isEmpty else {
            onFailure?("There is nothing on the clipboard to paste.")
            return
        }
        guard let link = ClipboardLink.classify(text) else {
            onFailure?("That is not a package link, a source repository, or a KagiStore link.")
            return
        }
        onPaste(link)
    }
}
