import SwiftUI
import UniformTypeIdentifiers
import QuickLook
import KagiStoreKit

/// Local workspace browser with safe import, preview, archive inspection,
/// export, editing, and delete actions. It never traverses outside the
/// app's own sandbox and never follows symlinks into other locations.
struct FilesView: View {
    @State private var currentDirectory = AppEnvironment.workspaceDirectory
    @State private var items: [WorkspaceItem] = []
    @State private var showingImporter = false
    @State private var selectedForDelete: WorkspaceItem?
    @State private var previewURL: URL?
    @State private var archiveURL: URL?
    @State private var editorURL: URL?
    @State private var shareItems: [Any]?
    @State private var statusMessage: String?

    private let fileManager = FileManager.default

    var body: some View {
        List {
            Section {
                LabeledContent("Location", value: relativePath(currentDirectory))
                LabeledContent("Items", value: "\(items.count)")
                Button("Import into this folder", systemImage: "square.and.arrow.down") {
                    showingImporter = true
                }
            } header: {
                Text("Workspace")
            } footer: {
                Text("This browser can only access KagiStore's app-owned workspace. Imported files are copied into the sandbox; external app containers are not accessible on iOS.")
            }

            Section("Contents") {
                if !isRoot {
                    Button("Parent folder", systemImage: "arrow.up.doc") {
                        currentDirectory.deleteLastPathComponent()
                        reload()
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView("Folder is empty",
                                           systemImage: "folder",
                                           description: Text("Import a file or select a package in the Library."))
                } else {
                    ForEach(items) { item in
                        WorkspaceRow(item: item) {
                            open(item)
                        } onShare: {
                            shareItems = [item.url]
                        } onDelete: {
                            selectedForDelete = item
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise", action: reload)
            }
        }
        .task(perform: reload)
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: Binding(
            get: { archiveURL != nil },
            set: { if !$0 { archiveURL = nil } }
        )) {
            if let archiveURL {
                ArchiveContentsSheet(url: archiveURL)
            }
        }
        .sheet(isPresented: Binding(
            get: { editorURL != nil },
            set: { if !$0 { editorURL = nil; reload() } }
        )) {
            if let editorURL {
                WorkspaceTextEditor(url: editorURL, root: rootDirectory)
            }
        }
        .sheet(isPresented: Binding(
            get: { shareItems != nil },
            set: { if !$0 { shareItems = nil } }
        )) {
            if let shareItems {
                ShareSheet(items: shareItems)
            }
        }
        .confirmationDialog("Delete this workspace item?", isPresented: Binding(
            get: { selectedForDelete != nil },
            set: { if !$0 { selectedForDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                deleteSelected()
            }
            Button("Cancel", role: .cancel) { selectedForDelete = nil }
        } message: {
            Text("This permanently deletes the selected item from KagiStore's workspace.")
        }
        .alert("Files", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var rootDirectory: URL {
        AppEnvironment.workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath()
    }

    private var isRoot: Bool {
        currentDirectory.standardizedFileURL.resolvingSymlinksInPath() == rootDirectory
    }

    private func reload() {
        do {
            try fileManager.createDirectory(at: rootDirectory,
                                            withIntermediateDirectories: true)
            let resolved = currentDirectory.standardizedFileURL.resolvingSymlinksInPath()
            guard Self.isContained(resolved, by: rootDirectory) else {
                currentDirectory = rootDirectory
                throw CocoaError(.fileReadNoPermission)
            }
            let urls = try fileManager.contentsOfDirectory(
                at: currentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles])
            items = urls.compactMap { url in
                guard let values = try? url.resourceValues(
                    forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]) else { return nil }
                return WorkspaceItem(url: url,
                                     isDirectory: values.isDirectory == true,
                                     isSymbolicLink: values.isSymbolicLink == true,
                                     size: Int64(values.fileSize ?? 0))
            }.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        } catch {
            items = []
            statusMessage = "This workspace folder could not be read: \(error.localizedDescription)"
        }
    }

    private func importFile(_ url: URL) {
        do {
            let destination = currentDirectory.standardizedFileURL.resolvingSymlinksInPath()
            guard Self.isContained(destination, by: rootDirectory) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let staged = try SecurityScopedFileCopier.copy(
                from: url,
                to: destination,
                maximumSize: 512 * 1_024 * 1_024)
            statusMessage = "Imported \(staged.lastPathComponent)."
            reload()
        } catch {
            statusMessage = "The selected file could not be imported: \(error.localizedDescription)"
        }
    }

    private func open(_ item: WorkspaceItem) {
        guard let values = try? item.url.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true,
              Self.isContained(item.url.standardizedFileURL.resolvingSymlinksInPath(),
                               by: rootDirectory) else {
            statusMessage = "This item is a symbolic link or is outside the workspace; it was not opened."
            return
        }
        if values.isDirectory == true {
            currentDirectory = item.url.standardizedFileURL
            reload()
            return
        }
        let ext = item.url.pathExtension.lowercased()
        if ["ipa", "tipa", "zip"].contains(ext) {
            archiveURL = item.url
        } else if ["txt", "log", "json", "xml", "plist", "md"].contains(ext) {
            editorURL = item.url
        } else {
            previewURL = item.url
        }
    }

    private func deleteSelected() {
        guard let item = selectedForDelete else { return }
        selectedForDelete = nil
        guard !item.isSymbolicLink else {
            statusMessage = "Symbolic links cannot be deleted from this browser."
            return
        }
        do {
            let resolved = item.url.standardizedFileURL.resolvingSymlinksInPath()
            guard Self.isContained(resolved, by: rootDirectory), resolved != rootDirectory else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try fileManager.removeItem(at: item.url)
            reload()
        } catch {
            statusMessage = "The item could not be deleted: \(error.localizedDescription)"
        }
    }

    private func relativePath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let root = rootDirectory.path
        return path == root ? "Workspace" : String(path.dropFirst(root.count + 1))
    }

    private static func isContained(_ candidate: URL, by root: URL) -> Bool {
        let candidatePath = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }
}

private struct WorkspaceItem: Identifiable {
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    let size: Int64
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

private struct WorkspaceRow: View {
    let item: WorkspaceItem
    let onOpen: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack {
                    Image(systemName: item.isDirectory ? "folder.fill" : icon)
                        .foregroundStyle(item.isDirectory ? Theme.accent : .secondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        Text(item.isSymbolicLink ? "Symbolic link · not followed" : item.isDirectory
                             ? "Folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                if !item.isDirectory && !item.isSymbolicLink {
                    Button("Share / export", systemImage: "square.and.arrow.up", action: onShare)
                }
                Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .disabled(item.isSymbolicLink)
        }
    }

    private var icon: String {
        switch item.url.pathExtension.lowercased() {
        case "ipa", "tipa": "app.dashed"
        case "zip", "deb": "archivebox"
        case "mobileprovision", "p12", "pfx": "lock.shield"
        case "txt", "log", "md": "doc.text"
        default: "doc"
        }
    }
}

private struct ArchiveContentsSheet: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [FileBackedZipArchiveReader.Entry] = []
    @State private var selectedText: String?
    @State private var status: String?
    @State private var filter = ""

    private var visibleEntries: [FileBackedZipArchiveReader.Entry] {
        let filtered = entries.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        return Array(filtered.prefix(5_000))
    }

    var body: some View {
        NavigationStack {
            List {
                if let status {
                    ContentUnavailableView("Archive unavailable", systemImage: "exclamationmark.triangle",
                                           description: Text(status))
                } else {
                    Section("\(entries.count) entries · showing up to 5,000") {
                        ForEach(visibleEntries.indices, id: \.self) { index in
                            let entry = visibleEntries[index]
                            Button {
                                preview(entry)
                            } label: {
                                HStack {
                                    Image(systemName: entry.isDirectory ? "folder" : "doc")
                                    Text(entry.name).lineLimit(1)
                                    Spacer()
                                    if !entry.isDirectory {
                                        Text(ByteCountFormatter.string(fromByteCount: entry.uncompressedSize, countStyle: .file))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(entry.isDirectory || entry.isSymbolicLink || entry.uncompressedSize > 1_048_576)
                        }
                    }
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, prompt: "Filter archive entries")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { load() }
            .sheet(isPresented: Binding(
                get: { selectedText != nil },
                set: { if !$0 { selectedText = nil } }
            )) {
                if let selectedText {
                    NavigationStack {
                        ScrollView { Text(selectedText).textSelection(.enabled).font(.system(.body, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).padding() }
                            .navigationTitle("Archive member")
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.selectedText = nil } } }
                    }
                }
            }
            .alert("Archive member", isPresented: Binding(
                get: { status != nil && selectedText == nil },
                set: { if !$0 { status = nil } }
            )) {
                Button("OK", role: .cancel) { status = nil }
            } message: { Text(status ?? "") }
        }
    }

    private func load() {
        do {
            entries = try FileBackedZipArchiveReader(contentsOf: url).entries
        } catch {
            status = error.localizedDescription
        }
    }

    private func preview(_ entry: FileBackedZipArchiveReader.Entry) {
        do {
            let reader = try FileBackedZipArchiveReader(contentsOf: url)
            let data = try reader.readEntry(named: entry.name, maximumBytes: 1_048_576)
            if entry.name.lowercased().hasSuffix(".plist") {
                let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                let xml = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
                selectedText = String(data: xml, encoding: .utf8) ?? "Property list is not UTF-8 text."
            } else if let text = String(data: data, encoding: .utf8) {
                selectedText = text
            } else {
                selectedText = data.map { String(format: "%02x", $0) }.chunkedHexPreview
            }
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct WorkspaceTextEditor: View {
    let url: URL
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var status: String?

    var body: some View {
        NavigationStack {
            Group {
                if let status {
                    ContentUnavailableView("Preview unavailable", systemImage: "doc.text.magnifyingglass", description: Text(status))
                } else {
                    TextEditor(text: $text).font(.system(.body, design: .monospaced))
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(status != nil)
                }
            }
            .task { load() }
            .alert("File", isPresented: Binding(
                get: { status != nil && !text.isEmpty },
                set: { if !$0 { status = nil } }
            )) {
                Button("OK", role: .cancel) { status = nil }
            } message: { Text(status ?? "") }
        }
    }

    private func load() {
        do {
            try validateWorkspaceFile()
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let size = attributes[.size] as? NSNumber, size.int64Value <= 1_048_576 else {
                throw CocoaError(.fileReadTooLarge)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let value = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            text = value
        } catch {
            status = error.localizedDescription
        }
    }

    private func save() {
        do {
            try validateWorkspaceFile()
            let ext = url.pathExtension.lowercased()
            if ext == "plist" {
                _ = try PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil)
            } else if ext == "json" {
                _ = try JSONSerialization.jsonObject(with: Data(text.utf8))
            }
            try Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
            dismiss()
        } catch {
            status = "The edit was not saved because validation or file writing failed: \(error.localizedDescription)"
        }
    }

    private func validateWorkspaceFile() throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.standardizedFileURL.path
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              resolved.path.hasPrefix(rootPath + "/") else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }
}

private extension [UInt8] {
    var chunkedHexPreview: String {
        stride(from: 0, to: count, by: 16).map { offset in
            let bytes = self[offset..<Swift.min(offset + 16, count)]
            return bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
    }
}
