//
//  LibraryImportController.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Observation
import KagiStoreKit

/// Tracks one pausable file import so the Library screen can show its progress.
@MainActor @Observable
final class LibraryImportController: Identifiable {
    let id = UUID()
    let fileName: String
    private(set) var progress = FileImportProgress(bytesCopied: 0, totalBytes: 0)
    private(set) var state: FileImportState = .pending
    private let source: URL
    private let directory: URL
    private let maximumSize: Int64?
    private(set) var extractionProgress: (completed: Int, total: Int) = (0, 0)
    private(set) var isExtracting = false
    @ObservationIgnored private var session: ChunkedFileImportSession?
    @ObservationIgnored private var extractionControl: ArchiveExtractionControl?

    init(source: URL, directory: URL, maximumSize: Int64? = nil) {
        self.source = source
        self.directory = directory
        self.maximumSize = maximumSize
        self.fileName = source.lastPathComponent
    }

    var isPaused: Bool {
        isExtracting ? (extractionControl?.isPaused ?? false) : state == .paused
    }

    /// Copies the file into app storage. Throws `CancellationError` after `cancel()`.
    func run() async throws -> URL {
        let session = ChunkedFileImportSession(
            source: source,
            directory: directory,
            maximumSize: maximumSize,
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

    /// Extracts archive members into a staging directory, reporting progress
    /// and observing pause/cancel requests between members.
    func runExtraction(from archive: URL, to destination: URL) async throws {
        isExtracting = true
        let control = ArchiveExtractionControl()
        extractionControl = control
        defer {
            isExtracting = false
            extractionControl = nil
        }
        let onEntryProgress: @Sendable (Int, Int) -> Void = { [weak self] completed, total in
            Task { @MainActor in
                self?.extractionProgress = (completed, total)
            }
        }
        let extraction = Task.detached(priority: .userInitiated) {
            let reader = try FileBackedZipArchiveReader(contentsOf: archive)
            try reader.extract(
                prefix: "", to: destination, control: control,
                onEntryProgress: onEntryProgress)
            await MainActor.run { [weak self] in self?.state = .completed }
        }
        try await withTaskCancellationHandler {
            try await extraction.value
        } onCancel: {
            control.cancel()
        }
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
