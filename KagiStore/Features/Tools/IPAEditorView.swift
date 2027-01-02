//
//  IPAEditorView.swift
//  KagiStore
//
//  Copyright © 2027 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers

/// Direct entry point into the existing transactional IPA package editor.
/// The editor itself owns safe extraction, file/Info.plist editing, change
/// review, archive validation, export, and handoff to the unified signing queue.
struct IPAEditorView: View {
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore

    @State private var isPickingPackage = false
    @State private var editorURL: URL?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Button {
                    isPickingPackage = true
                } label: {
                    Label("Choose IPA or TIPA…", systemImage: "doc.badge.plus")
                }
                if let editorURL {
                    LabeledContent("Selected package", value: editorURL.lastPathComponent)
                    Button {
                        openEditor(for: editorURL)
                    } label: {
                        Label("Open package editor", systemImage: "pencil.and.list.clipboard")
                    }
                }
            } header: {
                Text("Package")
            } footer: {
                Text(
                    "This opens the established transactional editor: browse and edit safe package resources, edit app and nested Info.plist files, review changes, repack and validate, then submit the exact exported IPA to the existing signing queue."
                )
            }
        }
        .navigationTitle("IPA Editor")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isPickingPackage,
            allowedContentTypes: [
                UTType(filenameExtension: "ipa") ?? .archive,
                UTType(filenameExtension: "tipa") ?? .archive,
            ],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                editorURL = url
                errorMessage = nil
                openEditor(for: url)
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .sheet(
            isPresented: Binding(
                get: { editorURL != nil },
                set: { if !$0 { editorURL = nil } }
            )
        ) {
            if let editorURL {
                PackageEditWorkflowView(sourceURL: editorURL)
                    .environmentObject(downloadStore)
                    .environmentObject(packageOptionsStore)
                    .kagiEnvironment()
            }
        }
        .alert(
            "IPA Editor",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func openEditor(for url: URL) {
        editorURL = url
    }
}
