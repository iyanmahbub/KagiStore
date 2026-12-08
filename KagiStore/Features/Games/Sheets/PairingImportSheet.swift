// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI
import UniformTypeIdentifiers

/// Explains the pairing-file requirement and hosts the system file importer.
struct PairingImportSheet: View {
    let onPick: (Result<[URL], any Error>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showingImporter = false

    var body: some View {
        NavigationStack {
            List {
                Section("Accepted formats") {
                    Label("Lockdown pairing record (.plist)", systemImage: "doc.text")
                    Label("iOS Remote Pairing record (.rppairing)", systemImage: "iphone.gen3.badge.key")
                }
                Section {
                    Text("""
                    The current AFC/JIT transports accept classic Lockdown pairing records at
                    \(AFCTunnelInstaller.defaultHost). Remote Pairing records are validated and
                    stored securely, but no RPPairing/TLS-PSK/CDTunnel provider is bundled to use
                    them for a tunnel. Records are limited to \(PairingFileValidator.maximumFileSize / 1_024) KiB.
                    """
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("Choose pairing file", systemImage: "square.and.arrow.down")
                    }
                }
            }
            .navigationTitle("Import Pairing File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .propertyList],
                allowsMultipleSelection: false
            ) { result in
                onPick(result)
                dismiss()
            }
        }
        .presentationDetents([.medium, .large])
    }
}
