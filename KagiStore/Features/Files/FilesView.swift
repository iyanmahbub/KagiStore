//
//  FilesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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
    @State private var showingFolderImporter = false
    @State private var selectedForDelete: WorkspaceItem?
    @State private var previewURL: URL?
    @State private var archiveURL: URL?
    @State private var editorURL: URL?
    @State private var usesStructuredPlistEditor = false
    @State private var hexURL: URL?
    @State private var shareItems: [Any]?
    @State private var activeImport: LibraryImportController?
    @State private var folderNameMode: WorkspaceFolderNameMode?
    @State private var statusMessage: String?
    @State private var showingWebManager = false

    private let fileManager = FileManager.default

    var body: some View {
        List {
            Section {
                LabeledContent("Location", value: relativePath(currentDirectory))
                LabeledContent("Items", value: "\(items.count)")
                Button("Import into this folder", systemImage: "square.and.arrow.down") {
                    showingImporter = true
                }
                .disabled(activeImport != nil)
                Button("Import a folder", systemImage: "folder.badge.plus") {
                    showingFolderImporter = true
                }
                .disabled(activeImport != nil)
            } header: {
                Text("Workspace")
            } footer: {
                Text(
                    "This browser can only access KagiStore's app-owned workspace. Imported files are copied into the sandbox; external app containers are not accessible on iOS."
                )
            }

            Section("Contents") {
                if let activeImport {
                    LibraryImportProgressRow(controller: activeImport)
                }
                if !isRoot {
                    Button("Parent folder", systemImage: "arrow.up.doc") {
                        currentDirectory.deleteLastPathComponent()
                        reload()
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView(
                        "Folder is empty",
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
                        } onRename: {
                            folderNameMode = .rename(item)
                        } onHex: {
                            hexURL = item.url
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("New folder", systemImage: "folder.badge.plus") {
                    folderNameMode = .create
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Web Manager", systemImage: "network") {
                    showingWebManager = true
                }
                Button("Refresh", systemImage: "arrow.clockwise", action: reload)
            }
        }
        .task {
            reload()
        }
        .sheet(isPresented: $showingWebManager) {
            WebManagerView(rootDirectory: rootDirectory)
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data]
        ) { result in
            guard case .success(let url) = result else { return }
            importFile(url)
        }
        .fileImporter(
            isPresented: $showingFolderImporter,
            allowedContentTypes: [.folder]
        ) { result in
            guard case .success(let url) = result else { return }
            importFolder(url)
        }
        .quickLookPreview($previewURL)
        .sheet(item: $folderNameMode) { mode in
            WorkspaceFolderNameSheet(
                title: mode.title,
                initialName: mode.initialName
            ) { name in
                switch mode {
                case .create:
                    createFolder(named: name)
                case .rename(let item):
                    rename(item, to: name)
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { archiveURL != nil },
                set: { if !$0 { archiveURL = nil } }
            )
        ) {
            if let archiveURL {
                ArchiveContentsSheet(url: archiveURL)
                    .kagiEnvironment()
            }
        }
        .sheet(
            isPresented: Binding(
                get: { editorURL != nil },
                set: {
                    if !$0 {
                        editorURL = nil
                        usesStructuredPlistEditor = false
                        reload()
                    }
                }
            )
        ) {
            if let editorURL {
                if usesStructuredPlistEditor {
                    WorkspacePropertyListEditor(url: editorURL, root: rootDirectory)
                } else {
                    WorkspaceTextEditor(url: editorURL, root: rootDirectory)
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { hexURL != nil },
                set: { if !$0 { hexURL = nil; reload() } }
            )
        ) {
            if let hexURL {
                HexEditorView(url: hexURL, workspace: rootDirectory)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )
        ) {
            if let shareItems {
                ShareSheet(items: shareItems)
            }
        }
        .confirmationDialog(
            "Delete this workspace item?",
            isPresented: Binding(
                get: { selectedForDelete != nil },
                set: { if !$0 { selectedForDelete = nil } }
            )
        ) {
            Button("Delete", role: .destructive) {
                deleteSelected()
            }
            Button("Cancel", role: .cancel) { selectedForDelete = nil }
        } message: {
            Text("This permanently deletes the selected item from KagiStore's workspace.")
        }
        .alert(
            "Files",
            isPresented: Binding(
                get: { statusMessage != nil },
                set: { if !$0 { statusMessage = nil } }
            )
        ) {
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
            try fileManager.createDirectory(
                at: rootDirectory,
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
                guard
                    let values = try? url.resourceValues(
                        forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                else { return nil }
                return WorkspaceItem(
                    url: url,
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

    private func createFolder(named name: String) {
        do {
            try WorkspaceFileOperations.createFolder(
                named: name,
                in: currentDirectory,
                root: rootDirectory)
            reload()
        } catch {
            statusMessage = "The folder could not be created: \(error.localizedDescription)"
        }
    }

    private func rename(_ item: WorkspaceItem, to name: String) {
        do {
            let source = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let destination = try WorkspaceFileOperations.rename(
                itemAt: item.url,
                to: name,
                root: rootDirectory)
            if currentDirectory.standardizedFileURL.resolvingSymlinksInPath() == source {
                currentDirectory = destination
            }
            reload()
        } catch {
            statusMessage = "The item could not be renamed: \(error.localizedDescription)"
        }
    }

    private func importFile(_ url: URL) {
        guard activeImport == nil else { return }
        let destination = currentDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard Self.isContained(destination, by: rootDirectory) else {
            statusMessage = "The destination is outside the KagiStore workspace."
            return
        }

        // Reuse the Library's chunked import lifecycle so large files can be
        // observed, paused, resumed, or cancelled from this workspace too.
        let controller = LibraryImportController(
            source: url,
            directory: destination,
            maximumSize: 512 * 1_024 * 1_024)
        activeImport = controller
        Task { @MainActor in
            do {
                let staged = try await controller.run()
                statusMessage = "Imported \(staged.lastPathComponent)."
            } catch SecurityScopedFileCopier.CopyError.notRegularFile {
                activeImport = nil
                // Keep support for app/framework bundle imports, which are
                // directories rather than a single streamable file.
                do {
                    let staged = try await Task.detached(priority: .userInitiated) {
                        try SecurityScopedFileCopier.copy(
                            from: url,
                            to: destination,
                            maximumSize: 512 * 1_024 * 1_024)
                    }.value
                    statusMessage = "Imported \(staged.lastPathComponent)."
                } catch {
                    statusMessage = "The selected file could not be imported: \(error.localizedDescription)"
                }
            } catch is CancellationError {
                statusMessage = "Import cancelled. Partial file data was discarded."
            } catch {
                statusMessage = "The selected file could not be imported: \(error.localizedDescription)"
            }
            if activeImport?.id == controller.id { activeImport = nil }
            reload()
        }
    }

    private func importFolder(_ url: URL) {
        do {
            let destination = currentDirectory.standardizedFileURL.resolvingSymlinksInPath()
            guard Self.isContained(destination, by: rootDirectory) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            let imported = try SafeDirectoryImporter.copy(
                from: url,
                to: destination,
                maximumSize: 512 * 1_024 * 1_024)
            statusMessage = "Imported folder ‘\(imported.lastPathComponent)’ into the workspace."
            reload()
        } catch {
            statusMessage = "The selected folder could not be imported: \(error.localizedDescription)"
        }
    }

    private func open(_ item: WorkspaceItem) {
        guard
            let values = try? item.url.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isSymbolicLink != true,
            Self.isContained(
                item.url.standardizedFileURL.resolvingSymlinksInPath(),
                by: rootDirectory)
        else {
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
        } else if ext == "plist" {
            usesStructuredPlistEditor = true
            editorURL = item.url
        } else if ["txt", "log", "json", "xml", "md"].contains(ext) {
            usesStructuredPlistEditor = false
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

private enum WorkspaceFolderNameMode: Identifiable {
    case create
    case rename(WorkspaceItem)

    var id: String {
        switch self {
        case .create: "create-folder"
        case .rename(let item): "rename-\(item.url.path)"
        }
    }

    var title: String {
        switch self {
        case .create: "New folder"
        case .rename: "Rename item"
        }
    }

    var initialName: String {
        switch self {
        case .create: ""
        case .rename(let item): item.name
        }
    }
}

private struct WorkspaceFolderNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    let title: String
    let onSave: (String) -> Void

    init(title: String, initialName: String, onSave: @escaping (String) -> Void) {
        self.title = title
        self.onSave = onSave
        _name = State(initialValue: initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(name)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.height(190)])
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
    let onRename: () -> Void
    let onHex: () -> Void

    private var icon: String {
        switch item.url.pathExtension.lowercased() {
        case "ipa", "tipa": "app.dashed"
        case "zip", "deb": "archivebox"
        case "mobileprovision", "p12", "pfx": "lock.shield"
        case "txt", "log", "md": "doc.text"
        default: "doc"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack {
                    Image(systemName: item.isDirectory ? "folder.fill" : icon)
                        .foregroundStyle(item.isDirectory ? Theme.accent : .secondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        Text(
                            item.isSymbolicLink
                                ? "Symbolic link · not followed"
                                : item.isDirectory
                                    ? "Folder" : ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                if !item.isSymbolicLink {
                    Button("Rename", systemImage: "pencil", action: onRename)
                }
                if !item.isDirectory && !item.isSymbolicLink {
                    Button("Inspect bytes", systemImage: "number", action: onHex)
                    Button("Share / export", systemImage: "square.and.arrow.up", action: onShare)
                }
                Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
            }
            .disabled(item.isSymbolicLink)
        }
    }
}

private struct HexEditorView: View {
    let url: URL
    let workspace: URL
    @Environment(\.dismiss) private var dismiss
    @State private var page: HexFileDocument.Page?
    @State private var offsetText = "0"
    @State private var editingOffset: Int64?
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var lineCount: Int {
        guard let page else { return 0 }
        return (page.bytes.count + 15) / 16
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && page == nil {
                    ProgressView("Reading file…")
                } else if let page {
                    List {
                        Section {
                            HStack {
                                TextField("Byte offset", text: $offsetText)
                                    .keyboardType(.asciiCapable)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.system(.body, design: .monospaced))
                                Button("Go") { jumpToOffset() }
                            }
                            LabeledContent("File size", value: ByteCountFormatter.string(fromByteCount: page.fileSize, countStyle: .file))
                            LabeledContent("Page", value: "\(page.offset)–\(page.offset + Int64(page.bytes.count))")
                        }

                        Section("Offset · Hex bytes · ASCII") {
                            ForEach(0..<lineCount, id: \.self) { line in
                                hexLine(line, page: page)
                            }
                        }
                    }
                    .listStyle(.plain)
                } else {
                    ContentUnavailableView(
                        "File unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage ?? "The file could not be inspected."))
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Next", systemImage: "chevron.right") { nextPage() }
                        .disabled(page.map { $0.offset + Int64($0.bytes.count) >= $0.fileSize } ?? true)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Previous", systemImage: "chevron.left") { previousPage() }
                        .disabled(page.map { $0.offset == 0 } ?? true)
                }
            }
            .task { await loadPage(at: 0) }
            .sheet(
                isPresented: Binding(
                    get: { editingOffset != nil },
                    set: { if !$0 { editingOffset = nil } }
                )
            ) {
                if let editingOffset, let page {
                    let localOffset = Int(editingOffset - page.offset)
                    if page.bytes.indices.contains(localOffset) {
                        HexByteEditorSheet(
                            offset: editingOffset,
                            value: page.bytes[localOffset]
                        ) { value in
                            await replaceByte(value, at: editingOffset, page: page)
                        }
                    }
                }
            }
            .alert(
                "Hex editor",
                isPresented: Binding(
                    get: { errorMessage != nil && page != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .overlay {
                if isSaving { ProgressView("Saving…").padding().background(.regularMaterial, in: Capsule()) }
            }
        }
    }

    @ViewBuilder
    private func hexLine(_ line: Int, page: HexFileDocument.Page) -> some View {
        let start = line * 16
        let end = min(start + 16, page.bytes.count)
        let bytes = Array(page.bytes[start..<end])
        let lineOffset = page.offset + Int64(start)
        HStack(alignment: .top, spacing: 8) {
            Text(String(format: "%08llX", lineOffset))
                .foregroundStyle(Theme.accent)
                .frame(width: 74, alignment: .leading)
            HStack(spacing: 2) {
                ForEach(bytes.indices, id: \.self) { index in
                    Button(String(format: "%02X", bytes[index])) {
                        editingOffset = lineOffset + Int64(index)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .frame(minWidth: 19)
                    .accessibilityLabel("Byte at offset \(lineOffset + Int64(index)): \(String(format: "%02X", bytes[index]))")
                }
                Spacer(minLength: 0)
            }
            Text(ascii(bytes))
                .foregroundStyle(Theme.success)
                .lineLimit(1)
        }
        .font(.system(.caption2, design: .monospaced))
        .textSelection(.enabled)
        .padding(.vertical, 2)
    }

    private func ascii(_ bytes: [UInt8]) -> String {
        String(
            bytes.map { byte in
                (byte >= 32 && byte <= 126) ? Character(UnicodeScalar(byte)) : "."
            })
    }

    private func jumpToOffset() {
        let trimmed = offsetText.trimmingCharacters(in: .whitespacesAndNewlines)
        let offset: Int64?
        if trimmed.lowercased().hasPrefix("0x") {
            offset = Int64(trimmed.dropFirst(2), radix: 16)
        } else {
            offset = Int64(trimmed)
        }
        guard let offset, let page, offset >= 0, offset <= page.fileSize else {
            errorMessage = "Enter a valid decimal offset or 0x-prefixed hexadecimal offset within the file."
            return
        }
        Task { await loadPage(at: offset) }
    }

    private func previousPage() {
        guard let page else { return }
        Task { await loadPage(at: max(0, page.offset - Int64(HexFileDocument.pageSize))) }
    }

    private func nextPage() {
        guard let page else { return }
        Task { await loadPage(at: page.offset + Int64(page.bytes.count)) }
    }

    private func loadPage(at offset: Int64) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try HexFileDocument.readPage(
                    at: url, workspace: workspace,
                    offset: offset)
            }.value
            page = loaded
            offsetText = String(loaded.offset)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func replaceByte(
        _ value: UInt8, at offset: Int64,
        page expectedPage: HexFileDocument.Page
    ) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                try HexFileDocument.replaceByte(
                    at: url, workspace: workspace,
                    fileOffset: offset, with: value,
                    expectedPage: expectedPage)
            }.value
            await loadPage(at: expectedPage.offset)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

private struct HexByteEditorSheet: View {
    let offset: Int64
    let value: UInt8
    let onSave: (UInt8) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(offset: Int64, value: UInt8, onSave: @escaping (UInt8) async -> Bool) {
        self.offset = offset
        self.value = value
        self.onSave = onSave
        _text = State(initialValue: String(format: "%02X", value))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Byte at offset \(offset)") {
                    TextField("00–FF", text: $text)
                        .font(.system(.title2, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                    Text("Enter exactly two hexadecimal digits. File size is unchanged.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.danger)
                }
            }
            .navigationTitle("Edit byte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(isSaving || parsedValue == nil)
                }
            }
            .overlay {
                if isSaving { ProgressView("Writing…").padding().background(.regularMaterial, in: Capsule()) }
            }
        }
    }

    private var parsedValue: UInt8? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count == 2 else { return nil }
        return UInt8(normalized, radix: 16)
    }

    private func save() async {
        guard let parsedValue else { return }
        isSaving = true
        defer { isSaving = false }
        if await onSave(parsedValue) {
            dismiss()
        } else {
            errorMessage = "The byte was not written. The file may have changed or may no longer be editable."
        }
    }
}

private struct ArchiveContentsSheet: View {
    let url: URL
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [FileBackedZipArchiveReader.Entry] = []
    @State private var selectedText: String?
    @State private var status: String?
    @State private var transferMessage: String?
    @State private var isExtracting = false
    @State private var showingPackageEditor = false
    @State private var filter = ""

    private var visibleEntries: [FileBackedZipArchiveReader.Entry] {
        let filtered = entries.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        return Array(filtered.prefix(5_000))
    }

    var body: some View {
        NavigationStack {
            archiveContent
        }
        .task { load() }
        .sheet(isPresented: $showingPackageEditor) {
            PackageEditWorkflowView(sourceURL: url)
                .environmentObject(downloadStore)
                .environmentObject(packageOptionsStore)
                .kagiEnvironment()
        }
        .sheet(
            isPresented: Binding(
                get: { selectedText != nil },
                set: { if !$0 { selectedText = nil } }
            )
        ) {
            if let selectedText {
                AnyView(
                    NavigationStack {
                        AnyView(
                            ScrollView {
                                Text(selectedText)
                                    .textSelection(.enabled)
                                    .font(.system(.body, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding()
                            }
                            .navigationTitle("Archive member")
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { self.selectedText = nil }
                                }
                            }
                        )
                    }
                )
            }
        }
        .alert(
            "Archive",
            isPresented: Binding(
                get: { transferMessage != nil || status != nil && selectedText == nil },
                set: { if !$0 { status = nil; transferMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                status = nil; transferMessage = nil
            }
        } message: {
            Text(transferMessage ?? status ?? "")
        }
    }

    private var archiveContent: AnyView {
        AnyView(
            List {
                Section("Archive actions") {
                    Button("Edit package metadata", systemImage: "pencil.and.list.clipboard") {
                        showingPackageEditor = true
                    }
                    .disabled(!["ipa", "tipa"].contains(url.pathExtension.lowercased()))
                    Button("Extract entire archive", systemImage: "archivebox") {
                        extractArchive()
                    }
                    .disabled(isExtracting)
                    if isExtracting { ProgressView("Extracting safely…") }
                }
                DurableExtractionSessionsSection()

                Section {
                    SearchBarView(text: $filter, placeholder: "Filter archive entries")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                if let status {
                    ContentUnavailableView(
                        "Archive unavailable", systemImage: "exclamationmark.triangle",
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        )
    }

    private func extractArchive() {
        guard !isExtracting else { return }
        isExtracting = true
        Task { @MainActor in
            defer { isExtracting = false }
            do {
                let result = try await environment.runDurableArchiveExtraction(from: url)
                transferMessage = "Extraction completed in the workspace: \(result.outputDirectory.path)"
            } catch {
                transferMessage = "The archive was not fully extracted: \(error.localizedDescription)"
            }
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
                selectedText = Array(data).chunkedHexPreview
            }
        } catch {
            status = error.localizedDescription
        }
    }
}

struct PackageEditWorkflowView: View {
    let sourceURL: URL
    private let libraryBundleIdentifier: String?
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @Environment(\.dismiss) private var dismiss
    @State private var packageDirectory: URL?
    @State private var packageBaseline: IPAPackageWorkspace.Snapshot?
    @State private var plistPaths: [String] = []
    @State private var showingFileBrowser = false
    @State private var packageWasModified = false
    @State private var editingPath: String?
    @State private var exportedURL: URL?
    @State private var exportedInfo: AppBundleInfo?
    @State private var showingShare = false
    @State private var showingExportInspection = false
    @State private var isPreparing = false
    @State private var extractionControl: ArchiveExtractionControl?
    @State private var isRepacking = false
    @State private var isSubmitting = false
    @State private var notice: String?

    init(sourceURL: URL, libraryBundleIdentifier: String? = nil) {
        self.sourceURL = sourceURL
        self.libraryBundleIdentifier = libraryBundleIdentifier
    }

    private var workspaceRoot: URL {
        AppEnvironment.workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath()
    }

    var body: some View {
        NavigationStack {
            Form {
                sourcePackageSection
                packageContentsSection
                metadataSection
                validationSection
                exportedOutputSection
                if let notice {
                    Section("Status") {
                        Text(notice)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Edit IPA package")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { preparePackage() }
            .sheet(isPresented: Binding(
                get: { editingPath != nil },
                set: {
                    if !$0 {
                        editingPath = nil
                        refreshPlistPaths()
                        invalidatePreviousExport()
                    }
                }
            )) {
                if let packageDirectory, let editingPath {
                    WorkspacePropertyListEditor(
                        url: packageDirectory.appendingPathComponent(editingPath),
                        root: workspaceRoot)
                }
            }
            .sheet(isPresented: $showingShare) {
                if let exportedURL {
                    ShareSheet(items: [exportedURL])
                }
            }
            .sheet(isPresented: $showingExportInspection) {
                NavigationStack {
                    IPAInspectionView(packageURL: exportedURL)
                }
                .kagiEnvironment()
            }
            .sheet(isPresented: Binding(
                get: { showingFileBrowser },
                set: {
                    showingFileBrowser = $0
                    if !$0, packageWasModified {
                        refreshPlistPaths()
                        invalidatePreviousExport()
                        packageWasModified = false
                    }
                }
            )) {
                if let packageDirectory, let packageBaseline {
                    PackageFileBrowserSheet(
                        packageDirectory: packageDirectory,
                        packageWasModified: $packageWasModified,
                        baseline: packageBaseline)
                }
            }
        }
    }

    @ViewBuilder
    private var sourcePackageSection: some View {
                Section("Source package") {
                    LabeledContent("File", value: sourceURL.lastPathComponent)
                    if isPreparing {
                        ProgressView("Validating and extracting safely…")
                        HStack {
                            Button(extractionControl?.isPaused == true ? "Resume" : "Pause", systemImage: extractionControl?.isPaused == true ? "play.fill" : "pause.fill") {
                                guard let extractionControl else { return }
                                if extractionControl.isPaused { extractionControl.resume() }
                                else { extractionControl.pause() }
                            }
                            Button("Cancel extraction", systemImage: "xmark.circle", role: .destructive) {
                                extractionControl?.cancel()
                            }
                        }
                    } else if packageDirectory == nil {
                        Button(
                            "Prepare package for editing",
                            systemImage: "pencil.and.list.clipboard"
                        ) {
                            preparePackage()
                        }
                    } else {
                        Text(
                            "An isolated workspace copy is ready. "
                                + "The imported archive remains unchanged.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
    }

    @ViewBuilder
    private var packageContentsSection: some View {
                if packageDirectory != nil {
                    Section("Package contents") {
                        Button("Browse and edit files", systemImage: "folder.badge.gearshape") {
                            showingFileBrowser = true
                        }
                        Text("Add, replace, rename, or remove regular resource files. Executables, Info.plists, profiles, entitlements, and signature data remain protected and must use their existing review workflows.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
    }

    @ViewBuilder
    private var metadataSection: some View {
                if !plistPaths.isEmpty {
                    Section("App and nested bundle metadata") {
                        ForEach(plistPaths, id: \.self) { path in
                            Button {
                                editingPath = path
                            } label: {
                                Label(path, systemImage: "doc.text")
                                    .lineLimit(2)
                            }
                        }
                    }
                }
    }

    @ViewBuilder
    private var validationSection: some View {
                Section {
                    Text(
                        "Editing Info.plist changes package bytes and invalidates any existing code "
                            + "signature. This workflow does not grant entitlements or change the "
                            + "embedded profile. Resign the exported IPA; the existing signer "
                            + "rechecks profile authorization.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        repackPackage()
                    } label: {
                        if isRepacking {
                            ProgressView("Validating and repacking…")
                        } else {
                            Label("Repack edited IPA", systemImage: "archivebox")
                        }
                    }
                    .disabled(
                        packageDirectory == nil || isPreparing || isRepacking || plistPaths.isEmpty)
                } header: {
                    Text("Validate and export")
                }
    }

    @ViewBuilder
    private var exportedOutputSection: some View {
                if let exportedURL, let exportedInfo {
                    Section("Validated output") {
                        LabeledContent("App", value: exportedInfo.displayName)
                        LabeledContent("Bundle ID", value: exportedInfo.bundleIdentifier)
                        LabeledContent("Extensions", value: "\(exportedInfo.extensions.count)")
                        Text(exportedURL.lastPathComponent)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Text(
                            "This output has not been signed by this edit. Any original signature "
                                + "may be invalid. Signing status is reported only by the signing "
                                + "workflow after verification.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text(
                            "Signing starts from this exported IPA and applies current Package "
                                + "Options. Entitlement and app-group requests are rechecked "
                                + "against the selected provisioning profile.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        LabeledContent("Package edits", value: packageOptionsStore.installEdits == nil ? "None" : "Configured for signing")
                        LabeledContent("Injection payloads", value: "\(packageOptionsStore.injections.count)")
                        ForEach(packageOptionsStore.injections, id: \.path) { injection in
                            Label(injection.lastPathComponent, systemImage: "shippingbox")
                                .font(.caption)
                        }
                        LabeledContent("App-group requests", value: "\(packageOptionsStore.installAppGroups?.count ?? 0)")
                        LabeledContent("Entitlement override keys", value: "\(packageOptionsStore.installEntitlementOverrides.count)")
                        ForEach(packageOptionsStore.installEntitlementOverrides.keys.sorted(), id: \.self) { key in
                            Text(key)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text("File editing does not grant entitlements or add injections. These queued signing requests are reviewed and authorized by the existing signing workflow; signing readiness is distinct from an unsigned repack and from installation.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Inspect edited IPA", systemImage: "doc.viewfinder") {
                            showingExportInspection = true
                        }
                        Button("Share / export IPA", systemImage: "square.and.arrow.up") {
                            showingShare = true
                        }
                        Button {
                            submitFinalPackageForSigning(exportedURL)
                        } label: {
                            if isSubmitting {
                                ProgressView("Submitting final IPA…")
                            } else {
                                Label("Send this IPA to signing", systemImage: "signature")
                            }
                        }
                        .disabled(isSubmitting)
                    }
                }
    }

    private func preparePackage() {
        guard !isPreparing, packageDirectory == nil else { return }
        isPreparing = true
        notice = nil
        let control = ArchiveExtractionControl()
        extractionControl = control
        Task { @MainActor in
            defer {
                isPreparing = false
                extractionControl = nil
            }
            do {
                let source = sourceURL
                let root = workspaceRoot.appendingPathComponent(
                    "IPAEditWorkspaces", isDirectory: true)
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let directory = try IPAPackageWorkspace.extract(
                        from: source, into: root, control: control)
                    do {
                        let baseline = try IPAPackageWorkspace.snapshot(
                            of: directory, control: control)
                        return (directory, baseline)
                    } catch {
                        try? FileManager.default.removeItem(at: directory)
                        throw error
                    }
                }.value
                packageDirectory = prepared.0
                packageBaseline = prepared.1
                refreshPlistPaths()
                if plistPaths.isEmpty {
                    notice =
                        "The package was safely extracted, but no app-bundle Info.plist was found."
                }
            } catch {
                notice = "The package was not extracted: \(error.localizedDescription)"
            }
        }
    }

    private func refreshPlistPaths() {
        guard let packageDirectory else { return }
        do {
            plistPaths = try IPAPackageWorkspace.infoPlistPaths(in: packageDirectory)
        } catch {
            notice = "Bundle metadata could not be listed: \(error.localizedDescription)"
        }
    }

    private func invalidatePreviousExport() {
        guard exportedURL != nil else { return }
        exportedURL = nil
        exportedInfo = nil
        notice = "The editable package changed after the last export. That output was cleared from this session; make a new export, then review and sign that exact IPA."
    }

    private func repackPackage() {
        guard let packageDirectory, !isRepacking else { return }
        isRepacking = true
        notice = nil
        Task { @MainActor in
            defer { isRepacking = false }
            do {
                let stem = URL(fileURLWithPath: sourceURL.lastPathComponent)
                    .deletingPathExtension().lastPathComponent
                let outputDirectory = workspaceRoot.appendingPathComponent(
                    "IPAExports", isDirectory: true)
                let outputURL = outputDirectory.appendingPathComponent(
                    "\(stem)-edited-\(UUID().uuidString.prefix(8)).ipa")
                let info = try await Task.detached(priority: .userInitiated) {
                    try IPAPackageWorkspace.repack(directory: packageDirectory, to: outputURL)
                }.value
                exportedURL = outputURL
                exportedInfo = info
                notice =
                    "Repacking and structural validation succeeded. The output is unsigned or "
                        + "signature-invalid until the existing signing workflow completes successfully."
                if let libraryBundleIdentifier {
                    let recorded = await libraryStore.recordEditedPackage(
                        bundleIdentifier: libraryBundleIdentifier, at: outputURL)
                    notice = (notice ?? "") + (recorded
                        ? " Verified parent/output digest lineage was added to the Library."
                        : " The export remains available, but Library lineage could not be recorded: \(libraryStore.importError ?? "no matching retained package").")
                }
            } catch {
                notice =
                    "No output IPA was published; the original archive and editable workspace "
                        + "are unchanged. \(error.localizedDescription)"
            }
        }
    }

    private func submitFinalPackageForSigning(_ finalURL: URL) {
        guard !isSubmitting else { return }
        isSubmitting = true
        notice = nil
        Task { @MainActor in
            await downloadStore.startBatchSigning(
                from: [finalURL],
                edits: packageOptionsStore.installEdits,
                injections: libraryBundleIdentifier.map { packageOptionsStore.injections(forBundleIdentifier: $0) } ?? [],
                injectionOptions: packageOptionsStore.injectionOptions,
                appGroups: packageOptionsStore.installAppGroups,
                entitlementOverrides: packageOptionsStore.installEntitlementOverrides)
            isSubmitting = false
            let queueResult = downloadStore.signingBatchNotice ?? "No queue result was returned."
            notice =
                "Signing queue: \(queueResult) Check Downloads for the per-item signing and "
                    + "verification result; this does not claim installation."
        }
    }
}

private struct PackageFileBrowserSheet: View {
    let packageDirectory: URL
    @Binding var packageWasModified: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var currentPath = ""
    @State private var entries: [IPAPackageWorkspace.FileEntry] = []
    let baseline: IPAPackageWorkspace.Snapshot
    @State private var changes: [IPAPackageWorkspace.FileChange] = []
    @State private var hasReviewedCurrentPackage = false
    @State private var showingImporter = false
    @State private var pendingImportURL: URL?
    @State private var pendingImportPath = ""
    @State private var showingReplaceConfirmation = false
    @State private var selectedForRemoval: IPAPackageWorkspace.FileEntry?
    @State private var renamingEntry: IPAPackageWorkspace.FileEntry?
    @State private var newName = ""
    @State private var isLoading = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Package path", value: currentPath.isEmpty ? "/" : currentPath)
                    Button("Add file…", systemImage: "doc.badge.plus") {
                        showingImporter = true
                    }
                    .disabled(isLoading)
                } header: {
                    Text("Workspace copy")
                } footer: {
                    Text("Changes are local to the extracted copy. Exporting creates a new unsigned or signature-invalid IPA; signing readiness and installation are separate checks.")
                }

                Section("Review changes · \(changes.count)") {
                        if changes.isEmpty {
                            Text("No package content changes detected.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(changes) { change in
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(change.kind.rawValue.capitalized, systemImage: change.kind == .removed ? "minus.circle" : "pencil.circle")
                                    Text(change.previousPath.map { "\($0) → \(change.path)" } ?? change.path)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                    Text("\(ByteCountFormatter.string(fromByteCount: change.byteCount, countStyle: .file)) · \(change.signingSensitive ? "signing-sensitive; re-review profile and entitlements" : "resource changed; code signature invalidated") · resigning required")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    Text("Baseline captured \(baseline.capturedAt.formatted(date: .abbreviated, time: .shortened)). Reports for the original IPA remain tied to that unchanged archive; they do not describe this edited workspace. Validate and inspect the newly exported IPA before signing.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Files") {
                    if !currentPath.isEmpty {
                        Button("Parent folder", systemImage: "arrow.up.doc") {
                            currentPath = String(currentPath.split(separator: "/").dropLast().joined(separator: "/"))
                            refresh()
                        }
                        .disabled(isLoading)
                    }
                    if entries.isEmpty {
                        ContentUnavailableView("No files here", systemImage: "folder", description: Text("Select Add file or go to a parent directory."))
                    }
                    ForEach(entries) { entry in
                        HStack {
                            Button {
                                if entry.isDirectory {
                                    currentPath = entry.path
                                    refresh()
                                }
                            } label: {
                                Label(entry.name, systemImage: entry.isDirectory ? "folder" : (entry.isProtected ? "lock.doc" : "doc"))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoading || !entry.isDirectory)
                            if !entry.isDirectory && !entry.isProtected {
                                Menu {
                                    Button("Rename…", systemImage: "pencil") {
                                        renamingEntry = entry
                                        newName = URL(fileURLWithPath: entry.path).lastPathComponent
                                    }
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        selectedForRemoval = entry
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                        .padding(.horizontal, 6)
                                }
                                .accessibilityLabel("Actions for \(entry.name)")
                                .disabled(isLoading)
                            }
                        }
                        LabeledContent(entry.isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file), value: entry.isProtected ? "Protected" : (entry.isExecutable ? "Executable · protected" : "Resource"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let notice {
                    Section("Status") {
                        Text(notice)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Package files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh", systemImage: "arrow.clockwise") { refresh(recomputeChanges: true) }
                        .disabled(isLoading)
                }
            }
            .task { refresh(recomputeChanges: true) }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.data]) { result in
                guard case .success(let source) = result else { return }
                importFile(source)
            }
            .alert("Rename resource file", isPresented: Binding(
                get: { renamingEntry != nil },
                set: { if !$0 { renamingEntry = nil } }
            )) {
                TextField("New name", text: $newName)
                Button("Cancel", role: .cancel) { renamingEntry = nil }
                Button("Rename") { renameSelectedFile() }
            } message: {
                Text("Choose a name in this folder. Protected bundle files cannot be renamed.")
            }
            .confirmationDialog(
                pendingImportURL == nil
                    ? "Remove \(selectedForRemoval?.name ?? "file")?"
                    : "Replace \(URL(fileURLWithPath: pendingImportPath).lastPathComponent)?",
                isPresented: Binding(
                    get: { showingReplaceConfirmation || selectedForRemoval != nil },
                    set: {
                        if !$0 {
                            showingReplaceConfirmation = false
                            pendingImportURL = nil
                            pendingImportPath = ""
                            selectedForRemoval = nil
                        }
                    }
                ),
                titleVisibility: .visible
            ) {
                if let pendingImportURL {
                    Button("Replace resource", role: .destructive) {
                        copyImportedFile(pendingImportURL, to: pendingImportPath, replacing: true)
                        self.pendingImportURL = nil
                        pendingImportPath = ""
                    }
                } else if selectedForRemoval != nil {
                    Button("Remove file", role: .destructive) { removeSelectedFile() }
                }
                Button("Cancel", role: .cancel) {
                    pendingImportURL = nil
                    pendingImportPath = ""
                    selectedForRemoval = nil
                }
            } message: {
                if pendingImportURL != nil {
                    Text("The existing regular resource will be moved to a recovery slot until the replacement validates. Protected bundle files cannot be replaced here.")
                } else {
                    Text("The file will be removed from this editable workspace. The source IPA is unchanged.")
                }
            }
        }
    }

    private func refresh(recomputeChanges: Bool = false) {
        guard !isLoading else { return }
        isLoading = true
        let needsDiff = recomputeChanges || !hasReviewedCurrentPackage
        Task { @MainActor in
            defer { isLoading = false }
            do {
                let directory = packageDirectory
                let path = currentPath
                let initialSnapshot = baseline
                let shouldRecompute = needsDiff
                let result = try await Task.detached(priority: .userInitiated) {
                    let entries = try IPAPackageWorkspace.files(in: directory, relativeDirectory: path)
                    let changes = shouldRecompute
                        ? try IPAPackageWorkspace.changes(from: initialSnapshot, in: directory)
                        : nil
                    return (entries, changes)
                }.value
                entries = result.0
                if let refreshedChanges = result.1 {
                    changes = refreshedChanges
                    hasReviewedCurrentPackage = true
                }
            } catch {
                notice = "Package contents or change review could not be refreshed: \(error.localizedDescription)"
            }
        }
    }

    private func importFile(_ source: URL) {
        guard !isLoading else { return }
        let target = currentPath.isEmpty ? source.lastPathComponent : currentPath + "/" + source.lastPathComponent
        if let existing = entries.first(where: {
            $0.name.precomposedStringWithCanonicalMapping.lowercased()
                == source.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        }) {
            guard !existing.isDirectory, !existing.isProtected else {
                notice = "A protected file already occupies that package path; choose another file name."
                return
            }
            pendingImportURL = source
            pendingImportPath = target
            showingReplaceConfirmation = true
            return
        }
        copyImportedFile(source, to: target, replacing: false)
    }

    private func copyImportedFile(_ source: URL, to target: String, replacing: Bool) {
        guard !isLoading else { return }
        isLoading = true
        let accessed = source.startAccessingSecurityScopedResource()
        let directory = packageDirectory
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try IPAPackageWorkspace.copyFile(
                        from: source, to: target, in: directory, replacing: replacing)
                }.value
                packageWasModified = true
                notice = "\(replacing ? "Replaced" : "Added") \(source.lastPathComponent). Review the change list before exporting."
                isLoading = false
                refresh(recomputeChanges: true)
            } catch {
                notice = "File was not added: \(error.localizedDescription)"
                isLoading = false
            }
            if accessed { source.stopAccessingSecurityScopedResource() }
        }
    }

    private func renameSelectedFile() {
        guard !isLoading, let selected = renamingEntry else { return }
        let target = currentPath.isEmpty ? newName : currentPath + "/" + newName
        let directory = packageDirectory
        isLoading = true
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try IPAPackageWorkspace.renameFile(at: selected.path, to: target, in: directory)
                }.value
                packageWasModified = true
                renamingEntry = nil
                notice = "Renamed resource. Review the change list before exporting."
                isLoading = false
                refresh(recomputeChanges: true)
            } catch {
                notice = "File was not renamed: \(error.localizedDescription)"
                isLoading = false
            }
        }
    }

    private func removeSelectedFile() {
        guard !isLoading, let selected = selectedForRemoval else { return }
        let directory = packageDirectory
        isLoading = true
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try IPAPackageWorkspace.removeFile(at: selected.path, in: directory)
                }.value
                packageWasModified = true
                selectedForRemoval = nil
                notice = "Removed resource. Review the change list before exporting."
                isLoading = false
                refresh(recomputeChanges: true)
            } catch {
                notice = "File was not removed: \(error.localizedDescription)"
                isLoading = false
            }
        }
    }
}

private struct WorkspacePropertyListEditor: View {
    private static let maximumVisibleRows = 2_000

    let url: URL
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @State private var document: WorkspacePlistDocument?
    @State private var initialData: Data?
    @State private var loadError: String?
    @State private var statusMessage: String?
    @State private var expandedPaths: Set<[WorkspacePlistPathComponent]> = []
    @State private var editingRow: WorkspacePlistRow?
    @State private var showingUnsavedAlert = false

    private var dirty: Bool {
        guard let document, let initialData else { return false }
        return document.propertyListData != initialData
    }

    private var rows: [WorkspacePlistRow] {
        guard let document, case .dictionary(let dictionary) = document.root else { return [] }
        var output: [WorkspacePlistRow] = []
        func append(
            name: String, value: WorkspacePlistValue,
            path: [WorkspacePlistPathComponent], depth: Int
        ) {
            guard output.count <= Self.maximumVisibleRows else { return }
            output.append(WorkspacePlistRow(
                name: name, value: value, path: path, depth: depth))
            guard expandedPaths.contains(path) else { return }
            switch value {
            case .dictionary(let children):
                for key in children.keys.sorted() {
                    guard output.count <= Self.maximumVisibleRows,
                        let child = children[key]
                    else { break }
                    append(name: key, value: child, path: path + [.key(key)], depth: depth + 1)
                }
            case .array(let children):
                for (index, child) in children.enumerated() {
                    guard output.count <= Self.maximumVisibleRows else { break }
                    append(name: "[\(index)]", value: child, path: path + [.index(index)], depth: depth + 1)
                }
            case .string, .boolean, .integer, .unsignedInteger, .real, .date, .data:
                break
            }
        }
        for key in dictionary.keys.sorted() {
            guard output.count <= Self.maximumVisibleRows,
                let value = dictionary[key]
            else { break }
            append(name: key, value: value, path: [.key(key)], depth: 0)
        }
        return output
    }

    private var hasMoreRows: Bool { rows.count > Self.maximumVisibleRows }

    var body: some View {
        NavigationStack {
            Group {
                if let loadError {
                    ContentUnavailableView(
                        "Property list unavailable",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text(loadError))
                } else if document == nil {
                    ProgressView("Loading property list…")
                } else {
                    List {
                        Section {
                            NavigationLink {
                                WorkspaceTextEditor(url: url, root: root)
                                    .kagiEnvironment()
                            } label: {
                                Label("Open raw plist text", systemImage: "chevron.left.forwardslash.chevron.right")
                            }
                            Text("This typed view edits existing values only. Use the raw editor to add or remove keys and collection entries.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if hasMoreRows {
                                Text("Showing the first \(Self.maximumVisibleRows.formatted()) visible entries. Collapse a collection or use the raw editor to reach other values.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        } header: {
                            Text("Structured plist")
                        }
                        if let statusMessage {
                            Section {
                                Text(statusMessage)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.danger)
                            }
                        }
                        Section("Values") {
                            ForEach(Array(rows.prefix(Self.maximumVisibleRows))) { row in
                                Button {
                                    if row.value.isContainer {
                                        if expandedPaths.contains(row.path) {
                                            expandedPaths.remove(row.path)
                                        } else {
                                            expandedPaths.insert(row.path)
                                        }
                                    } else if case .data = row.value {
                                        statusMessage = "Data values are read-only in the structured editor; use raw plist text to replace them."
                                    } else {
                                        editingRow = row
                                    }
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: row.value.isContainer
                                            ? (expandedPaths.contains(row.path) ? "chevron.down" : "chevron.right")
                                            : "text.cursor")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(row.value.isContainer ? Theme.accent : .secondary)
                                            .frame(width: 18)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(row.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .textSelection(.enabled)
                                            Text(row.value.summary)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 4)
                                        if !row.value.isContainer, !isReadOnly(row.value) {
                                            Image(systemName: "pencil")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.leading, CGFloat(min(row.depth, 12)) * 14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isReadOnly(row.value) && !row.value.isContainer)
                            }
                        }
                    }
                }
            }
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(document == nil || !dirty)
                }
            }
            .task { await load() }
            .sheet(isPresented: Binding(
                get: { editingRow != nil },
                set: { if !$0 { editingRow = nil } })) {
                    if let editingRow {
                        WorkspacePropertyListValueEditor(row: editingRow) { newValue in
                            guard let document else { return }
                            do {
                                self.document = try document.replacingLeaf(
                                    at: editingRow.path, with: newValue)
                                statusMessage = nil
                            } catch {
                                statusMessage = "The value was not changed: \(error.localizedDescription)"
                            }
                        }
                    }
                }
            .alert("Unsaved plist edits", isPresented: $showingUnsavedAlert) {
                Button("Save") { save() }
                Button("Discard", role: .destructive) { dismiss() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Save your structured changes before closing?")
            }
        }
    }

    private func isReadOnly(_ value: WorkspacePlistValue) -> Bool {
        if case .data = value { return true }
        return value.isContainer
    }

    private func load() async {
        guard document == nil, loadError == nil else { return }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try WorkspacePlistDocument.load(at: url, workspace: root)
            }.value
            document = loaded
            initialData = loaded.propertyListData
            if case .dictionary(let values) = loaded.root {
                expandedPaths = Set(values.keys.sorted().map { [.key($0)] })
            }
        } catch {
            loadError = "This file is not an editable dictionary plist in the app workspace: \(error.localizedDescription)"
        }
    }

    private func close() {
        if dirty {
            showingUnsavedAlert = true
        } else {
            dismiss()
        }
    }

    private func save() {
        guard let document else { return }
        do {
            try document.write(to: url, workspace: root)
            dismiss()
        } catch {
            statusMessage = "The edit was not saved: \(error.localizedDescription)"
        }
    }
}

private struct WorkspacePlistRow: Identifiable {
    let name: String
    let value: WorkspacePlistValue
    let path: [WorkspacePlistPathComponent]
    let depth: Int
    var id: [WorkspacePlistPathComponent] { path }
}

private struct WorkspacePropertyListValueEditor: View {
    let row: WorkspacePlistRow
    let onApply: (WorkspacePlistValue) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draftText: String
    @State private var draftBoolean: Bool
    @State private var draftDate: Date
    @State private var validationMessage: String?

    init(row: WorkspacePlistRow, onApply: @escaping (WorkspacePlistValue) -> Void) {
        self.row = row
        self.onApply = onApply
        switch row.value {
        case .string(let value): _draftText = State(initialValue: value)
        case .integer(let value): _draftText = State(initialValue: String(value))
        case .unsignedInteger(let value): _draftText = State(initialValue: String(value))
        case .real(let value): _draftText = State(initialValue: String(value))
        default: _draftText = State(initialValue: "")
        }
        if case .boolean(let value) = row.value {
            _draftBoolean = State(initialValue: value)
        } else {
            _draftBoolean = State(initialValue: false)
        }
        if case .date(let value) = row.value {
            _draftDate = State(initialValue: value)
        } else {
            _draftDate = State(initialValue: .now)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("\(row.name) · \(row.value.typeName)") {
                    switch row.value {
                    case .string:
                        TextEditor(text: $draftText)
                            .frame(minHeight: 120)
                    case .boolean:
                        Toggle("Enabled", isOn: $draftBoolean)
                    case .integer:
                        TextField("Integer", text: $draftText)
                            .keyboardType(.numbersAndPunctuation)
                    case .unsignedInteger:
                        TextField("Unsigned integer", text: $draftText)
                            .keyboardType(.numberPad)
                    case .real:
                        TextField("Number", text: $draftText)
                            .keyboardType(.numbersAndPunctuation)
                    case .date:
                        DatePicker("Date", selection: $draftDate)
                    case .data, .array, .dictionary:
                        Text("This value cannot be edited here.")
                            .foregroundStyle(.secondary)
                    }
                    if let validationMessage {
                        Text(validationMessage)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Edit plist value")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { apply() }
                        .disabled(isReadOnly)
                }
            }
        }
    }

    private var isReadOnly: Bool {
        if case .data = row.value { return true }
        return row.value.isContainer
    }

    private func apply() {
        let replacement: WorkspacePlistValue
        switch row.value {
        case .string:
            replacement = .string(draftText)
        case .boolean:
            replacement = .boolean(draftBoolean)
        case .integer:
            guard let value = Int64(draftText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                validationMessage = "Enter a valid signed 64-bit integer."
                return
            }
            replacement = .integer(value)
        case .unsignedInteger:
            guard let value = UInt64(draftText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                validationMessage = "Enter a valid unsigned 64-bit integer."
                return
            }
            replacement = .unsignedInteger(value)
        case .real:
            guard let value = Double(draftText.trimmingCharacters(in: .whitespacesAndNewlines)),
                value.isFinite
            else {
                validationMessage = "Enter a finite number."
                return
            }
            replacement = .real(value)
        case .date:
            replacement = .date(draftDate)
        case .data, .array, .dictionary:
            return
        }
        onApply(replacement)
        dismiss()
    }
}

private extension WorkspacePlistValue {
    var typeName: String {
        switch self {
        case .string: "String"
        case .boolean: "Boolean"
        case .integer: "Integer"
        case .unsignedInteger: "Unsigned integer"
        case .real: "Number"
        case .date: "Date"
        case .data: "Data"
        case .array: "Array"
        case .dictionary: "Dictionary"
        }
    }

    var summary: String {
        switch self {
        case .string(let value): value.isEmpty ? "Empty string" : value
        case .boolean(let value): value ? "true" : "false"
        case .integer(let value): String(value)
        case .unsignedInteger(let value): String(value)
        case .real(let value): String(value)
        case .date(let value): value.formatted(date: .abbreviated, time: .shortened)
        case .data(let value): "\(value.count.formatted()) bytes · read only"
        case .array(let value): "\(value.count.formatted()) items"
        case .dictionary(let value): "\(value.count.formatted()) keys"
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
            .alert(
                "File",
                isPresented: Binding(
                    get: { status != nil && !text.isEmpty },
                    set: { if !$0 { status = nil } }
                )
            ) {
                Button("OK", role: .cancel) { status = nil }
            } message: {
                Text(status ?? "")
            }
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
            resolved.path.hasPrefix(rootPath + "/")
        else {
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
