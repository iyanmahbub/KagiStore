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
    private(set) var isExtracting = false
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

    /// Streams the archive into a staging directory. Extraction runs as a
    /// single guarded pass; the row shows an indeterminate bar while it works.
    func runExtraction(from archive: URL, to destination: URL) async throws {
        isExtracting = true
        defer { isExtracting = false }
        try await Task.detached(priority: .userInitiated) { [weak self] in
            let reader = try ZipArchiveReader(contentsOf: archive)
            try reader.extract(prefix: "", to: destination)
            await MainActor.run { self?.state = .completed }
        }.value
    }

    func pause() {
        session?.pause()
    }

    func resume() {
        session?.resume()
    }

    func cancel() {
        session?.cancel()
    }
}
