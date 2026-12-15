// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Observation
import Storage

/// Tracks one pausable file import so the Library screen can show its progress.
@MainActor @Observable
final class LibraryImportController: Identifiable {
    let id = UUID()
    let fileName: String
    private(set) var progress = FileImportProgress(bytesCopied: 0, totalBytes: 0)
    private(set) var state: FileImportState = .pending
    private let source: URL
    private let directory: URL
    private(set) var extractionProgress: (completed: Int, total: Int) = (0, 0)
    private(set) var isExtracting = false
    @ObservationIgnored private var session: ChunkedFileImportSession?
    @ObservationIgnored private var extractionControl: ZipArchiveService.ExtractionControl?

    init(source: URL, directory: URL) {
        self.source = source
        self.directory = directory
        self.fileName = source.lastPathComponent
    }

    var isPaused: Bool { isExtracting ? (extractionControl?.isPaused ?? false) : state == .paused }

    /// Copies the file into app storage. Throws `CancellationError` after `cancel()`.
    func run() async throws -> URL {
        let session = ChunkedFileImportSession(
            source: source,
            directory: directory,
            onProgress: { [weak self] update in
                Task { @MainActor in self?.progress = update }
            },
            onStateChange: { [weak self] newState in
                Task { @MainActor in self?.state = newState }
            }
        )
        self.session = session
        return try await session.run()
    }

    /// Streams every archive entry into a staging directory, observing pause/cancel at entry boundaries.
    func runExtraction(from archive: URL, to destination: URL) async throws {
        isExtracting = true
        let control = ZipArchiveService.ExtractionControl()
        extractionControl = control
        defer {
            isExtracting = false
            extractionControl = nil
        }
        try await Task.detached(priority: .userInitiated) { [weak self] in
            try ZipArchiveService.extractArchive(
                at: archive,
                to: destination,
                control: control,
                onEntryProgress: { completed, total in
                    Task { @MainActor in
                        self?.extractionProgress = (completed, total)
                    }
                }
            )
        }.value
    }

    func pause() {
        if isExtracting { extractionControl?.pause() } else { session?.pause() }
    }

    func resume() {
        if isExtracting { extractionControl?.resume() } else { session?.resume() }
    }

    func cancel() {
        if isExtracting { extractionControl?.cancel() } else { session?.cancel() }
    }
}
