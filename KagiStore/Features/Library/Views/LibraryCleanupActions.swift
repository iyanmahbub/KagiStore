// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage

@MainActor
extension LibraryView {
    var activeSigningJobCount: Int {
        container.activeSigningOperations
            + container.downloads.downloads.filter { $0.status == .signingOnly }.count
    }

    func freeUpLibrarySpace() {
        guard FreeSpaceCleanupPolicy.mayRun(activeSigningOperationCount: activeSigningJobCount) else {
            statusMessage = "Free Up Space is paused while a signing or install job is active."
            return
        }
        guard !isCleaningLibrarySpace else { return }

        isCleaningLibrarySpace = true
        let protectedDownloads = Set(container.downloads.downloads.compactMap { download -> URL? in
            switch download.status {
            case .queued, .wifiDeferred, .signingOnly, .downloading, .paused:
                return download.localURL
            case .completed, .failed:
                return nil
            }
        })
        Task {
            defer { isCleaningLibrarySpace = false }
            do {
                let report = try await Task.detached(priority: .utility) {
                    try StorageCleaner.clearCache(protecting: protectedDownloads)
                    return WorkspaceCleaner().cleanTemporaryWorkspace(protecting: protectedDownloads)
                }.value
                statusMessage = "Temporary caches cleared. \(report.summary) Pending and active downloads were protected."
            } catch {
                statusMessage = "Could not free temporary space: \(error.localizedDescription)"
            }
        }
    }
}
