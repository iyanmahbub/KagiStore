// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

private struct LegalNoticeDocument: Identifiable {
    let title: String
    let contents: String

    var id: String { title }
}

/// Displays the repository's preserved license and notice files directly from the app bundle.
struct OpenSourceLegalNoticesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var documents: [LegalNoticeDocument] = []

    var body: some View {
        NavigationStack {
            List {
                if documents.isEmpty {
                    ContentUnavailableView(
                        "Legal notices unavailable",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("The bundled notice documents could not be loaded.")
                    )
                } else {
                    ForEach(documents) { document in
                        Section {
                            Text(document.contents)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } header: { Text(document.title) }
                    }
                }
            }
            .navigationTitle("Open-Source Legal Notices")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { documents = Self.loadBundledNotices() }
        }
    }

    private static func loadBundledNotices() -> [LegalNoticeDocument] {
        let resources = [
            ("Component Notices", "NOTICE"),
            ("KagiStore License", "LICENSE")
        ]
        return resources.compactMap { title, name in
            guard let url = Bundle.main.url(forResource: name, withExtension: nil),
                  let contents = try? String(contentsOf: url, encoding: .utf8) else {
                return nil
            }
            return LegalNoticeDocument(title: title, contents: contents)
        }
    }
}
