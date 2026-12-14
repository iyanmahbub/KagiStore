// Copyright (c) KagiStore. All rights reserved.

import Foundation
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
    @ObservationIgnored private var session: ChunkedFileImportSession?

    init(source: URL, directory: URL) {
        self.source = source
        self.directory = directory
        self.fileName = source.lastPathComponent
    }

    var isPaused: Bool { state == .paused }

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

    func pause() { session?.pause() }

    func resume() { session?.resume() }

    func cancel() { session?.cancel() }
}
