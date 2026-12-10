// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Presents the bundled source directory without performing network requests at display time.
struct CuratedDirectorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SourceTransferEntry] = []
    @State private var errorMessage: String?
    let onAdd: ([SourceTransferEntry]) -> Void

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    ContentUnavailableView(
                        "Directory unavailable",
                        systemImage: "books.vertical",
                        description: Text(errorMessage)
                    )
                } else if entries.isEmpty {
                    ProgressView("Loading directory…")
                } else {
                    ForEach(entries, id: \.url) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.name).font(.headline)
                                Text(entry.url.host ?? entry.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Add") {
                                onAdd([entry])
                                dismiss()
                            }
                                .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .navigationTitle("Curated Directory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { loadDirectory() }
        }
        .presentationDetents([.medium, .large])
    }

    private func loadDirectory() {
        guard let url = Bundle.main.url(forResource: "CuratedRepos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(CuratedRepositoryCatalog.self, from: data) else {
            errorMessage = "The bundled repository list could not be read."
            return
        }
        let parser = SourceFeedParser()
        entries = catalog.repos.compactMap { repository in
            guard let url = try? parser.normalizeSourceURL(repository.url) else { return nil }
            return SourceTransferEntry(name: repository.name, url: url)
        }
        if entries.isEmpty { errorMessage = "No valid sources are available in the directory." }
    }
}
