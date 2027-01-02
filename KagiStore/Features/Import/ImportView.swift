//
//  ImportView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers

/// Reuses the Library's staged import path, including package inspection,
/// durable archive recovery and the existing opt-in signing workflow.
struct ImportView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var showingImporter = false

    var body: some View {
        List {
            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label("Choose an IPA or TIPA from Files", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("quick.import.choose")
                Text("Imported packages are inspected before anything is signed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !environment.activeImports.isEmpty {
                Section("Imports in progress") {
                    ForEach(environment.activeImports) { controller in
                        LibraryImportProgressRow(controller: controller)
                    }
                }
            }
            if let status = environment.importStatus {
                Section("Import status") {
                    Text(status)
                        .font(.footnote)
                    Button("Dismiss") { environment.importStatus = nil }
                }
            }
        }
        .navigationTitle("Import")
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: PackageFileTypes.importable + [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task { await environment.importSelection(from: url) }
        }
    }
}
