// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import QuickLook
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A sandbox-scoped browser for the Library's app archives and supporting files.
struct LibraryFilesBrowserView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State var storageBreakdown: PrivateStorageBreakdown?
    @State var searchText = ""
    @State var folder: LibraryFileFolder = .inbox
    @State var sortOrder: LibraryFileSort = .name
    @State var externalFolderURL: URL?
    @AppStorage("files.externalFolderBookmark") var externalBookmark = ""
    @State var isExternalFolderAccessActive = false
    @State var showingExternalFolderImporter = false
    @State var inspectionURL: URL?
    @State var startsEditingInspection = false
    @State var showingInspection = false
    @State var temporaryMetrics = WorkspaceCleaner.TemporaryWorkspaceMetrics(itemCount: 0, byteCount: 0)
    @AppStorage("libraryFileLayout") private var layoutRawValue = LibraryFileLayout.list.rawValue
    @State var typeFilter: LibraryFileTypeFilter = .all
    @State var files: [URL] = []
    @State var selectedFiles = Set<URL>()
    @State var isSelecting = false
    @State var previewURL: URL?
    @State var pendingDeletion = Set<URL>()
    @State var showingDeleteConfirmation = false
    @State var shareItems: [URL] = []
    @State var showingShareSheet = false
    @State var showingTransferConsole = false
    @State var transferAddress: URL?
    @State var statusMessage: String?

    init(
        container: AppContainer,
        searchText: String = "",
        initialFolder: LibraryFileFolder = .inbox
    ) {
        self.container = container
        _searchText = State(initialValue: searchText)
        _folder = State(initialValue: initialFolder)
    }

    private var layout: LibraryFileLayout {
        LibraryFileLayout(rawValue: layoutRawValue) ?? .list
    }

    private var layoutBinding: Binding<LibraryFileLayout> {
        Binding(
            get: { LibraryFileLayout(rawValue: layoutRawValue) ?? .list },
            set: { layoutRawValue = $0.rawValue }
        )
    }

    private var visibleFiles: [URL] {
        files.filter { url in
            let matchesSearch = searchText.isEmpty
                || url.lastPathComponent.localizedCaseInsensitiveContains(searchText)
            return matchesSearch && typeFilter.matches(url)
        }.sorted(by: fileOrder)
    }

    var currentFolderURL: URL {
        folder == .external ? externalFolderURL ?? folder.url(container: container) : folder.url(container: container)
    }

    private func fileOrder(_ left: URL, _ right: URL) -> Bool {
        switch sortOrder {
        case .name:
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        case .modified:
            let leftDate = (try? left.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            let rightDate = (try? right.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            return leftDate > rightDate
        case .size:
            return fileByteCount(left) > fileByteCount(right)
        case .kind:
            let leftKind = left.pathExtension.localizedLowercase
            let rightKind = right.pathExtension.localizedLowercase
            if leftKind != rightKind { return leftKind < rightKind }
            return left.lastPathComponent < right.lastPathComponent
        }
    }

    private func fileByteCount(_ url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return Int64(size)
    }

    private func refreshStorageBreakdown() {
        let fileManager = FileManager.default
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first,
              let library = fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let retainedSources = libraryApps.compactMap { app -> URL? in
            guard app.originKind == "signed" else { return nil }
            return app.resolvedOriginalArchiveURL
        }
        storageBreakdown = PrivateStorageBreakdown.measure(
            documentsDirectory: documents,
            libraryDirectory: library,
            temporaryDirectory: fileManager.temporaryDirectory,
            retainedSourceBundles: retainedSources,
            fileManager: fileManager
        )
    }

    private var formattedTemporaryFileSize: String {
        ByteCountFormatter.string(fromByteCount: temporaryMetrics.byteCount, countStyle: .file)
    }

    @ViewBuilder
    private var privateStorageSummary: some View {
        if let storageBreakdown {
            VStack(alignment: .leading, spacing: 5) {
                Text("Private Storage")
                    .font(.caption.weight(.semibold))
                ForEach([
                    storageBreakdown.documents,
                    storageBreakdown.libraryDatabasesAndCaches,
                    storageBreakdown.temporaryStaging,
                    storageBreakdown.retainedResignSources
                ], id: \.title) { item in
                    HStack {
                        Text(item.title).foregroundStyle(.secondary)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                            .monospacedDigit()
                    }
                    .font(.caption2)
                }
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
    }

    @ViewBuilder
    private var temporaryCleanupControl: some View {
        if temporaryMetrics.itemCount > 0 {
            Button {
                let report = WorkspaceCleaner().cleanTemporaryWorkspace()
                temporaryMetrics = WorkspaceCleaner().temporaryWorkspaceMetrics()
                statusMessage = report.summary
            } label: {
                Label("Clean \(formattedTemporaryFileSize) Temp Files", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.orange.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            transferHubBanner
            privateStorageSummary
            temporaryCleanupControl
            folderBreadcrumbs
            fileControls
            if isSelecting { batchActions }
            ScrollView {
                TabBarScrollMarker()
                if visibleFiles.isEmpty {
                    ContentUnavailableView(
                        "No files here",
                        systemImage: "folder",
                        description: Text("Imported archives and files in this folder will appear here.")
                    )
                    .padding(.top, 28)
                } else if layout == .grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], spacing: 12) {
                        ForEach(visibleFiles, id: \.self) { file in
                            fileCard(file)
                        }
                    }
                    .padding(16)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleFiles, id: \.self) { file in
                            fileRow(file)
                            if file != visibleFiles.last { Divider().padding(.leading, 58) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .scrollIndicators(.hidden)
            .tracksTabBarScroll(for: .library)
        }
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .task {
            prepareFolders()
            restoreExternalFolderBookmark()
            refreshFiles()
            temporaryMetrics = WorkspaceCleaner().temporaryWorkspaceMetrics()
            refreshStorageBreakdown()
            await refreshTransferAddress()
        }
        .onDisappear {
            if isExternalFolderAccessActive {
                externalFolderURL?.stopAccessingSecurityScopedResource()
                isExternalFolderAccessActive = false
            }
        }
        .fileImporter(
            isPresented: $showingExternalFolderImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            selectExternalFolder(result)
        }
        .onChange(of: folder) { _, _ in
            selectedFiles.removeAll()
            refreshFiles()
        }
        .onChange(of: typeFilter) { _, _ in
            selectedFiles.formIntersection(visibleFiles)
        }
        .quickLookPreview($previewURL)
        .sheet(isPresented: $showingInspection) {
            if let inspectionURL {
                FileInspectorSheet(fileURL: inspectionURL, startsInEditMode: startsEditingInspection)
            }
        }
        .sheet(isPresented: $showingShareSheet) {
            LibraryActivitySheet(items: shareItems)
        }
        .sheet(isPresented: $showingTransferConsole) {
            NavigationStack {
                FilesView(container: container)
            }
        }
        .alert("Files", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
        .confirmationDialog(
            "Delete selected file(s)?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: Visibility.visible
        ) {
            Button("Delete", role: .destructive) { deletePendingFiles() }
            Button("Cancel", role: .cancel) { pendingDeletion.removeAll() }
        } message: {
            Text("Deleted files cannot be recovered.")
        }
    }

    private var transferHubBanner: some View {
        Button { showingTransferConsole = true } label: {
            HStack(spacing: 11) {
                Image(systemName: "wifi.router.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("LAN / WebDAV Transfer Hub")
                        .font(.subheadline.weight(.semibold))
                    Text(transferAddress?.absoluteString ?? "Open to start a private local transfer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Circle()
                    .fill(transferAddress == nil ? Color.secondary.opacity(0.35) : Color.green)
                    .frame(width: 8, height: 8)
            }
            .padding(13)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .accessibilityHint("Opens transfer controls for the local Wi-Fi and WebDAV server.")
    }

    private var folderBreadcrumbs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(LibraryFileFolder.allCases) { item in
                    Button {
                        folder = item
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .foregroundStyle(folder == item ? Color.accentColor : Color.primary)
                            .background(
                                folder == item
                                    ? Color.accentColor.opacity(0.14)
                                    : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(item == .external && externalFolderURL == nil)
                    .accessibilityAddTraits(folder == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.top, 10)
    }

    private var fileControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(folder.title)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                Button(isSelecting ? "Done" : "Select") {
                    isSelecting.toggle()
                    if !isSelecting { selectedFiles.removeAll() }
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                Picker("Layout", selection: layoutBinding) {
                    Image(systemName: "square.grid.2x2").tag(LibraryFileLayout.grid)
                    Image(systemName: "list.bullet").tag(LibraryFileLayout.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 76)
                .accessibilityLabel("File layout")
                Menu {
                    ForEach(LibraryFileSort.allCases) { option in
                        Button(option.title) { sortOrder = option }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort files")
            }
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search files", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())

                Menu {
                    ForEach(LibraryFileTypeFilter.allCases) { filter in
                        Button {
                            typeFilter = filter
                        } label: {
                            if typeFilter == filter {
                                Label(filter.title, systemImage: "checkmark")
                            } else {
                                Text(filter.title)
                            }
                        }
                    }
                    Divider()
                    Button {
                        showingExternalFolderImporter = true
                    } label: {
                        Label("Add external folder", systemImage: "folder.badge.plus")
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                }
                .accessibilityLabel("Filter files")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    private var batchActions: some View {
        HStack(spacing: 10) {
            Text("\(selectedFiles.count) selected")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Zip", systemImage: "archivebox") { createZip() }
                .disabled(selectedFiles.isEmpty)
            Button("Unzip", systemImage: "arrow.up.bin") { extractArchives() }
                .disabled(!selectedFiles.contains(where: isSupportedArchive))
            Button("Share", systemImage: "square.and.arrow.up") { shareSelection() }
                .disabled(selectedFiles.isEmpty)
            Menu("Move") {
                ForEach(LibraryFileFolder.allCases.filter { $0 != folder && $0 != .external }) { destination in
                    Button(destination.title) { moveSelection(to: destination) }
                }
            }
            .disabled(selectedFiles.isEmpty)
            Button("Delete", systemImage: "trash", role: .destructive) {
                requestDeletion(of: selectedFiles)
            }
            .disabled(selectedFiles.isEmpty)
        }
        .font(.caption.weight(.semibold))
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }
}
