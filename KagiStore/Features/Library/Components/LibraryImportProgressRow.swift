//
//  LibraryImportProgressRow.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Library row for a file that is being copied into app storage, with pause, resume, and cancel.
struct LibraryImportProgressRow: View {
    let controller: LibraryImportController

    private var statusText: String {
        if controller.isPaused { return "Paused" }
        if controller.isExtracting {
            let progress = controller.extractionProgress
            return progress.total == 0
                ? "Preparing extraction…"
                : "Entry \(progress.completed) of \(progress.total)"
        }
        let progress = controller.progress
        guard progress.totalBytes > 0 else { return "Preparing…" }
        let copied = ByteCountFormatter.string(fromByteCount: progress.bytesCopied, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file)
        return "\(copied) of \(total)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.fileName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button {
                    if controller.isPaused { controller.resume() } else { controller.pause() }
                } label: {
                    Image(systemName: controller.isPaused ? "play.fill" : "pause.fill")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel(controller.isPaused ? "Resume import" : "Pause import")
                Button(role: .destructive) {
                    controller.cancel()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Cancel import")
            }
            .buttonStyle(.borderless)
            if controller.isExtracting {
                let progress = controller.extractionProgress
                ProgressView(
                    value: progress.total > 0
                        ? Double(progress.completed) / Double(progress.total)
                        : nil
                )
                .progressViewStyle(.linear)
            } else {
                ProgressView(value: controller.progress.fraction)
                    .progressViewStyle(.linear)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.import-progress")
    }
}
