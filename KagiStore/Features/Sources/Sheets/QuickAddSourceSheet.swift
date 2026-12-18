// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

struct QuickAddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode: QuickAddSourceMode = .curated
    @State private var listText = ""
    @State private var curatedRepos: [CuratedRepository] = []
    @State private var curatedSearchText = ""
    @State private var selectedCuratedURLs: Set<String> = []
    @State private var showingScanner = false
    @State private var message: String?

    let existingURLs: Set<String>
    let onAdd: ([SourceTransferEntry]) -> Void

    init(existingURLs: Set<String> = [], onAdd: @escaping ([SourceTransferEntry]) -> Void) {
        self.existingURLs = existingURLs
        self.onAdd = onAdd
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                modePicker
                Group {
                    switch mode {
                    case .paste, .importList:
                        textEntry
                    case .scan:
                        scanPrompt
                    case .curated:
                        curatedPicker
                    }
                }
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("Add Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(primaryTitle, action: addCurrentSelection)
                        .disabled(!canAdd)
                }
            }
            .task {
                loadCuratedRepos()
            }
        }
        .sheet(isPresented: $showingScanner) {
            SourceQRScannerSheet { value in
                listText = value
                mode = .paste
                addText(value)
                showingScanner = false
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var modePicker: some View {
        HStack(spacing: 6) {
            ForEach(QuickAddSourceMode.allCases) { item in
                Button {
                    mode = item
                    message = nil
                    if item == .scan { showingScanner = true }
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 15, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(mode == item ? Color.accentColor : Color.secondary)
                    .background(mode == item ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var textEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(mode == .paste ? "Paste HTTPS repository links" : "Paste source-list JSON or one HTTPS URL per line")
                .font(.subheadline.weight(.semibold))
            TextEditor(text: $listText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("HTTPS repository URLs or JSON source list")
            HStack {
                PasteButton(payloadType: String.self) { values in
                    listText = values.joined(separator: "\n")
                    message = nil
                }
                .labelStyle(.titleAndIcon)
                Spacer()
                Text("Duplicates are removed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var scanPrompt: some View {
        ContentUnavailableView(
            "Scan a Source QR Code",
            systemImage: "qrcode.viewfinder",
            description: Text("The scanner opens automatically. Scanned HTTPS links are added immediately.")
        )
        .frame(maxHeight: .infinity)
    }

    private var filteredCuratedRepos: [CuratedRepository] {
        guard !curatedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return curatedRepos
        }
        return curatedRepos.filter {
            $0.name.localizedCaseInsensitiveContains(curatedSearchText)
                || $0.url.localizedCaseInsensitiveContains(curatedSearchText)
        }
    }

    private var curatedPicker: some View {
        List {
            Section {
                Text("Preloaded URL directory from RyukSign · not an endorsement by KagiStore.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label("Community feeds are unverified. Review each source and add only feeds you trust.",
                      systemImage: "exclamationmark.shield")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                TextField("Search preloaded feeds", text: $curatedSearchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text("Selected feeds are added to your source list; they are not fetched until you confirm the batch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if filteredCuratedRepos.isEmpty {
                ContentUnavailableView("No matching sources", systemImage: "magnifyingglass")
            } else {
                Section {
                    ForEach(filteredCuratedRepos, id: \.url) { repo in
                        Toggle(isOn: curatedBinding(for: repo)) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(repo.name).font(.subheadline.weight(.medium))
                                    if repo.verifiedOfficial == true {
                                        Label("Verified", systemImage: "checkmark.seal.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("Third-party")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                Text(repo.url).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                if let warning = repo.warning {
                                    Text(warning)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                } else if repo.requiresReview == true {
                                    Text("Not verified by KagiStore · review before adding")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } header: {
                    Text("Preloaded Sources")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    private var primaryTitle: String {
        mode == .curated ? "Add \(selectedCuratedURLs.count)" : mode == .scan ? "Done" : "Add Sources"
    }

    private var canAdd: Bool {
        switch mode {
        case .paste, .importList: !listText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .scan: false
        case .curated: !selectedCuratedURLs.isEmpty
        }
    }

    private func curatedBinding(for repo: CuratedRepository) -> Binding<Bool> {
        Binding(
            get: { selectedCuratedURLs.contains(repo.url) },
            set: { isSelected in
                if isSelected { selectedCuratedURLs.insert(repo.url) } else { selectedCuratedURLs.remove(repo.url) }
            }
        )
    }

    private func loadCuratedRepos() {
        guard let url = Bundle.main.url(forResource: "CuratedRepos", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(CuratedRepositoryCatalog.self, from: data) else {
            return
        }
        curatedRepos = catalog.repos
    }

    private func addCurrentSelection() {
        if mode == .curated {
            let selected = curatedRepos.filter { selectedCuratedURLs.contains($0.url) }
            let entries = selected.compactMap { repo -> SourceTransferEntry? in
                guard let url = try? SourceFeedParser().normalizeSourceURL(repo.url),
                      url.scheme?.lowercased() == "https" else { return nil }
                return SourceTransferEntry(name: repo.name, url: url)
            }
            finishAdding(entries)
        } else {
            addText(listText)
        }
    }

    private func addText(_ text: String) {
        do {
            let result = try SourceListTransfer().parse(data: Data(text.utf8))
            let safeEntries = result.entries.filter { $0.url.scheme?.lowercased() == "https" }
            guard !safeEntries.isEmpty else {
                message = "Only valid HTTPS source URLs can be added."
                return
            }
            if result.duplicateCount > 0 {
                message = "Removed \(result.duplicateCount) duplicate source link(s)."
            }
            finishAdding(safeEntries)
        } catch {
            message = "Enter a valid HTTPS URL, a JSON source list, or one URL per line."
        }
    }

    private func canonicalURLKey(_ rawValue: String) -> String {
        guard var components = URLComponents(string: rawValue.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        if components.path == "/" { components.path = "" }
        return components.string ?? rawValue
    }

    private func finishAdding(_ entries: [SourceTransferEntry]) {
        var seen = Set(existingURLs.map(canonicalURLKey))
        let unique = entries.filter { seen.insert(canonicalURLKey($0.url.absoluteString)).inserted }
        guard !unique.isEmpty else {
            message = "Every selected source is already configured."
            return
        }
        onAdd(unique)
        dismiss()
    }
}

private enum QuickAddSourceMode: String, CaseIterable, Identifiable {
    case paste, scan, importList, curated

    var id: String { rawValue }
    var title: String {
        switch self {
        case .paste: "Paste & Add"
        case .scan: "Scan QR Code"
        case .importList: "Import List"
        case .curated: "Curated"
        }
    }

    var symbol: String {
        switch self {
        case .paste: "link"
        case .scan: "qrcode.viewfinder"
        case .importList: "doc.text"
        case .curated: "books.vertical"
        }
    }
}
