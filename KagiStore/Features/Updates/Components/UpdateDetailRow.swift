// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import SwiftUI

/// Rich update card with release notes, compatibility hints, and signing continuity context.
struct UpdateDetailRow: View {
    let entry: AppUpdateTracker.Entry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShowingNotes = false

    private var decisionColor: Color {
        switch entry.decision {
        case .updateAvailable: .accentColor
        case .skipped: .orange
        case .held: .purple
        case .ignored: .secondary
        case .upToDate: .green
        }
    }

    private var decisionTitle: String {
        switch entry.decision {
        case .updateAvailable: "Update available"
        case .skipped: "Skipped"
        case .held: "Held"
        case .ignored: "Ignored"
        case .upToDate: "Current"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.installed.name)
                    .font(.headline)
                Spacer(minLength: 8)
                Text(decisionTitle)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(decisionColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(decisionColor)
            }
            versionComparison
            if let sourceName = entry.sourceName {
                Label("From \(sourceName)", systemImage: "shippingbox")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let available = entry.available {
                if let notes = available.releaseNotes, !notes.isEmpty {
                    notesDisclosure(notes)
                }
                if let minimumOS = available.minimumOSVersion,
                   PreSignValidator.compareVersions(currentOSVersion, isLessThan: minimumOS) {
                    Label("Requires iOS \(minimumOS) or later", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if available.isFreeAccountCompatible == false {
                    Label("May require a paid signing account", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if available.isTweaked == true {
                    Label(
                        "Tweaked package · review compatibility before updating",
                        systemImage: "puzzlepiece.extension"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if entry.installed.signedCertificateID != nil {
                Label(
                    "Signed app: keep its certificate identity available when reinstalling.",
                    systemImage: "checkmark.shield"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if !entry.installed.injectedTweakNames.isEmpty {
                Label("Tweak reinjection may be needed after installation.", systemImage: "puzzlepiece.extension")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let latestRelease = entry.latestRelease {
                Text("Release updated \(latestRelease.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var versionComparison: some View {
        HStack(spacing: 7) {
            Text(entry.installed.version)
                .strikethrough(entry.decision == .updateAvailable)
                .foregroundStyle(.secondary)
            if let available = entry.available {
                Image(systemName: "arrow.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(available.version)
                    .fontWeight(.semibold)
            }
            Spacer(minLength: 0)
            if let bytes = entry.available?.fileSizeBytes, bytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.subheadline.monospacedDigit())
    }

    private func notesDisclosure(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { isShowingNotes.toggle() }
            } label: {
                Label(isShowingNotes ? "Hide release notes" : "Release notes", systemImage: "text.alignleft")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.plain)
            if isShowingNotes {
                Text(notes)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var currentOSVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
