// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// One imported pairing record with export and store-handoff actions.
struct PairingRecordRow: View {
    let fileURL: URL
    var onShareToSideStore: () async -> Void
    var onShareToAltStore: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(fileURL.lastPathComponent)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            HStack {
                ShareLink(item: fileURL) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                Button("SideStore") { Task { await onShareToSideStore() } }
                Button("AltStore") { Task { await onShareToAltStore() } }
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }
}

/// Summary card for the most recently established debug session.
struct ActiveJITSessionCard: View {
    let session: JITDebuggerClient.Session

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Bundle", value: session.bundleIdentifier)
            LabeledContent("debugserver", value: session.debugServerHost)
            Text(
                "Attached \(session.attachedAt.formatted(date: .omitted, time: .standard)). "
                    + "The session ends when the app is terminated."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// Inline explanation of what a pairing tunnel can and cannot do.
struct PairingTunnelNotice: View {
    var body: some View {
        Text("Pairing records contain private device credentials. Share only with an app and device you trust.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
