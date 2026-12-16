// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreNetwork
import SwiftUI

@MainActor
extension LibraryFilesBrowserView {
    func fileCard(_ file: URL) -> some View {
        Button { activate(file) } label: {
            VStack(alignment: .leading, spacing: 9) {
                ZStack(alignment: .topTrailing) {
                    fileSymbol(for: file)
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity, minHeight: 70)
                        .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
                    if isSelecting, selectedFiles.contains(file) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .padding(5)
                    }
                }
                Text(file.lastPathComponent)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                Text(fileSize(file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(9)
            .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
        }
        .buttonStyle(.plain)
        .contextMenu { fileActions(for: file) }
    }

    func fileRow(_ file: URL) -> some View {
        HStack(spacing: 11) {
            Button { activate(file) } label: {
                HStack(spacing: 11) {
                    fileSymbol(for: file)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.tint)
                        .frame(width: 38, height: 38)
                        .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(file.lastPathComponent)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("\(fileSize(file)) · \(file.pathExtension.uppercased())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isSelecting {
                Button { toggleSelection(file) } label: {
                    Image(systemName: selectedFiles.contains(file) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selectedFiles.contains(file) ? Color.accentColor : Color.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            } else {
                Menu { fileActions(for: file) } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Actions for \(file.lastPathComponent)")
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .crystalSurface(cornerRadius: 14, tint: AppTheme.accent)
    }

    @ViewBuilder
    func fileActions(for file: URL) -> some View {
        if file.lastPathComponent.caseInsensitiveCompare("Info.plist") == .orderedSame {
            Button("Edit Info.plist", systemImage: "slider.horizontal.3") {
                inspectionURL = file
                startsEditingInspection = true
                showingInspection = true
            }
        }
        Button("Inspect and Checksum", systemImage: "number") {
            inspectionURL = file
            startsEditingInspection = false
            showingInspection = true
        }
        if canPreview(file) {
            Button("Quick Look", systemImage: "eye") { previewURL = file }
        }
        ShareLink(item: file) {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        if isSupportedArchive(file) {
            Button("Unzip", systemImage: "arrow.up.bin") {
                selectedFiles = [file]
                extractArchives()
            }
        }
        Button("Select", systemImage: "checkmark.circle") {
            isSelecting = true
            selectedFiles.insert(file)
        }
        Button("Delete", systemImage: "trash", role: .destructive) {
            requestDeletion(of: [file])
        }
    }

    func activate(_ file: URL) {
        if isSelecting {
            toggleSelection(file)
        } else if canPreview(file) {
            previewURL = file
        } else {
            statusMessage = "No Quick Look preview is available for this file type."
        }
    }

    func toggleSelection(_ file: URL) {
        if selectedFiles.contains(file) {
            selectedFiles.remove(file)
        } else {
            selectedFiles.insert(file)
        }
    }

    func requestDeletion(of fileURLs: Set<URL>) {
        guard !fileURLs.isEmpty else { return }
        pendingDeletion = fileURLs
        showingDeleteConfirmation = true
    }

    func deletePendingFiles() {
        var deletedCount = 0
        var failedCount = 0
        for fileURL in pendingDeletion {
            do {
                try FileManager.default.removeItem(at: fileURL)
                selectedFiles.remove(fileURL)
                deletedCount += 1
            } catch {
                failedCount += 1
            }
        }
        pendingDeletion.removeAll()
        if selectedFiles.isEmpty { isSelecting = false }
        refreshFiles()
        if failedCount == 0 {
            statusMessage = "Deleted \(deletedCount) file(s)."
        } else {
            statusMessage = "Deleted \(deletedCount); could not remove \(failedCount) file(s)."
        }
    }

    func selectExternalFolder(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let selectedURL = urls.first else {
            if case .failure(let error) = result { statusMessage = error.localizedDescription }
            return
        }
        if isExternalFolderAccessActive {
            externalFolderURL?.stopAccessingSecurityScopedResource()
        }
        let didStartAccess = selectedURL.startAccessingSecurityScopedResource()
        do {
            let bookmark = try selectedURL.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            externalBookmark = bookmark.base64EncodedString()
            externalFolderURL = selectedURL
            isExternalFolderAccessActive = didStartAccess
            folder = .external
            refreshFiles()
        } catch {
            if didStartAccess { selectedURL.stopAccessingSecurityScopedResource() }
            statusMessage = error.localizedDescription
        }
    }

    func restoreExternalFolderBookmark() {
        guard let data = Data(base64Encoded: externalBookmark) else { return }
        do {
            var isStale = false
            let restoredURL = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            externalFolderURL = restoredURL
            isExternalFolderAccessActive = restoredURL.startAccessingSecurityScopedResource()
            folder = .external
            if isStale {
                let refreshed = try restoredURL.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                externalBookmark = refreshed.base64EncodedString()
            }
        } catch {
            externalBookmark = ""
        }
    }

    func moveSelection(to destination: LibraryFileFolder) {
        let targetDirectory = destination.url(container: container)
        do {
            try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
            for source in selectedFiles {
                let target = targetDirectory.appendingPathComponent(source.lastPathComponent)
                guard !FileManager.default.fileExists(atPath: target.path) else { continue }
                try FileManager.default.copyItem(at: source, to: target)
                try FileManager.default.removeItem(at: source)
            }
            selectedFiles.removeAll()
            isSelecting = false
            refreshFiles()
            statusMessage = "Moved selected files to \(destination.title)."
        } catch {
            refreshFiles()
            statusMessage = error.localizedDescription
        }
    }

    func refreshFiles() {
        let directory = currentFolderURL
        if folder != .external {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
    }

    func prepareFolders() {
        for item in LibraryFileFolder.allCases where item != .external {
            try? FileManager.default.createDirectory(
                at: item.url(container: container),
                withIntermediateDirectories: true
            )
        }
    }

    func refreshTransferAddress() async {
        transferAddress = await container.transferHubServer.currentAddress()?.url
    }

    func createZip() {
        guard !selectedFiles.isEmpty else { return }
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(
            "KagiZip-\(UUID().uuidString)",
            isDirectory: true
        )
        let output = currentFolderURL
            .appendingPathComponent("Selection-\(Int(Date().timeIntervalSince1970)).zip")
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: staging) }
            let sortedFiles = selectedFiles.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for (index, file) in sortedFiles.enumerated() {
                let name = "\(index + 1)-\(file.lastPathComponent)"
                try manager.copyItem(at: file, to: staging.appendingPathComponent(name))
            }
            try ZipArchiveService.createArchive(from: staging, to: output, fileManager: manager)
            statusMessage = "Created \(output.lastPathComponent)."
            selectedFiles.removeAll()
            refreshFiles()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func extractArchives() {
        let archives = selectedFiles.filter(isSupportedArchive)
        guard !archives.isEmpty else { return }
        do {
            for archive in archives {
                let destination = currentFolderURL
                    .appendingPathComponent(archive.deletingPathExtension().lastPathComponent, isDirectory: true)
                try ZipArchiveService.extractArchive(at: archive, to: destination)
            }
            statusMessage = "Extracted \(archives.count) archive(s)."
            selectedFiles.removeAll()
            refreshFiles()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func shareSelection() {
        shareItems = selectedFiles.sorted { $0.lastPathComponent < $1.lastPathComponent }
        showingShareSheet = !shareItems.isEmpty
    }

    func isSupportedArchive(_ url: URL) -> Bool {
        ["zip", "ipa", "tipa"].contains(url.pathExtension.lowercased())
    }

    func canPreview(_ url: URL) -> Bool {
        ["ipa", "tipa", "deb", "zip", "pdf", "txt", "log", "json", "plist"]
            .contains(url.pathExtension.lowercased())
    }

    func fileSize(_ url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        let bytes = Int64(values?.fileSize ?? 0)
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func fileSymbol(for url: URL) -> Image {
        switch url.pathExtension.lowercased() {
        case "ipa", "tipa": Image(systemName: "app.dashed")
        case "deb": Image(systemName: "shippingbox")
        case "zip": Image(systemName: "archivebox")
        case "p12", "mobileprovision": Image(systemName: "checkmark.seal")
        default: Image(systemName: "doc")
        }
    }
}
