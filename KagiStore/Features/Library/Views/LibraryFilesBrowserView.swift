// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import QuickLook
import SwiftUI
import UIKit

/// A sandbox-scoped browser for the Library's app archives and supporting files.
struct LibraryFilesBrowserView: View {
    let container: AppContainer
    let searchText: String

    @State var folder: LibraryFileFolder = .inbox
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
            let matchesSearch = searchText.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(searchText)
            return matchesSearch && typeFilter.matches(url)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            transferHubBanner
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
            refreshFiles()
            await refreshTransferAddress()
        }
        .onChange(of: folder) { _, _ in
            selectedFiles.removeAll()
            refreshFiles()
        }
        .onChange(of: typeFilter) { _, _ in
            selectedFiles.formIntersection(visibleFiles)
        }
        .quickLookPreview($previewURL)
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
                    .accessibilityAddTraits(folder == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.top, 10)
    }

    private var fileControls: some View {
        VStack(spacing: 10) {
            HStack {
                Text(folder.title)
                    .font(.headline)
                Spacer()
                Button(isSelecting ? "Done" : "Select") {
                    isSelecting.toggle()
                    if !isSelecting { selectedFiles.removeAll() }
                }
                .font(.subheadline.weight(.semibold))
                Picker("Layout", selection: layoutBinding) {
                    Image(systemName: "square.grid.2x2").tag(LibraryFileLayout.grid)
                    Image(systemName: "list.bullet").tag(LibraryFileLayout.list)
                }
                .pickerStyle(.segmented)
                .frame(width: 88)
                .accessibilityLabel("File layout")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryFileTypeFilter.allCases) { filter in
                        Button {
                            typeFilter = filter
                        } label: {
                            Text(filter.title)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    typeFilter == filter ? Color.accentColor.opacity(0.14) : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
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
