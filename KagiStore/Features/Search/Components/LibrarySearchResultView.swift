// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Actionable detail sheet destination for an app found in the local Library search scope.
struct LibrarySearchResultView: View {
    let app: StoredLibraryApp
    let container: AppContainer

    @State private var showingSigning = false

    var body: some View {
        List {
            Section("Application") {
                LabeledContent("Name", value: app.name)
                LabeledContent("Bundle ID", value: app.bundleIdentifier)
                    .textSelection(.enabled)
                LabeledContent("Version", value: app.version)
                LabeledContent("Library status", value: app.originKind.capitalized)
                if let expirationDate = app.expirationDate {
                    LabeledContent(
                        "Signing expires",
                        value: expirationDate.formatted(date: .abbreviated, time: .omitted)
                    )
                }
                if !app.injectedTweakNames.isEmpty {
                    LabeledContent("Injected tweaks", value: app.injectedTweakNames.joined(separator: ", "))
                }
            }

            Section("Actions") {
                Button {
                    showingSigning = true
                } label: {
                    Label(
                        app.originKind == "signed" ? "Re-sign Application" : "Sign Application",
                        systemImage: "signature"
                    )
                }
                .disabled(app.archiveURL == nil && app.originalArchiveURL == nil)
                if let archiveURL = app.archiveURL ?? app.originalArchiveURL {
                    ShareLink(item: archiveURL) {
                        Label("Share IPA", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingSigning) {
            SigningSheetView(app: app, container: container)
        }
    }
}
