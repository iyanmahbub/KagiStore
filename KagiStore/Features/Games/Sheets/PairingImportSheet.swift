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
                Section {
                    Label("Lockdown pairing record (.plist)", systemImage: "doc.text")
                    Label("iOS Remote Pairing record (.rppairing)", systemImage: "iphone.gen3.badge.key")
                } header: { Text("Accepted formats") }
                Section {
                    Text("""
                    Classic Lockdown and Remote Pairing records are validated and stored securely. The selected record determines the session protocol; Remote Pairing requires iOS 17.4 or later and opens device services through the local tunnel at \(AFCTunnelInstaller.defaultHost). Records are limited to \(PairingFileValidator.maximumFileSize / 1_024) KiB.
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
