// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Background-capable transport for package downloads.
///
/// iOS suspends a foreground `URLSession` when the app leaves the screen, which stalls
/// multi-gigabyte IPAs. This transport hands transfers to a `URLSessionConfiguration.background`
/// session identified by ``sessionIdentifier`` so the system continues them and relaunches
/// the app to deliver results. Resume data is persisted per task so a failed or cancelled
/// transfer restarts from the last byte instead of zero.
public final class BackgroundDownloadTransport: NSObject, @unchecked Sendable {
    /// Events surfaced to the queue for persistence and Live Activity updates.
    public enum Event: Sendable {
        case progress(id: UUID, received: Int64, expected: Int64?)
        case finished(id: UUID, fileURL: URL)
        case failed(id: UUID, error: String, resumeData: Data?)
        case paused(id: UUID, resumeData: Data?)
    }

    public enum TransportError: LocalizedError, Equatable {
        case invalidResponse
        case httpStatus(Int)
        case missingFile

        public var errorDescription: String? {
            switch self {
            case .invalidResponse: "The server returned an invalid response."
            case .httpStatus(let code): "The server responded with HTTP \(code)."
            case .missingFile: "The download finished without a file."
            }
        }
    }

    /// Identifier the app delegate uses to re-attach after a background relaunch.
    public static let sessionIdentifier = "com.kagistore.app.downloads"

    private let configuration: URLSessionConfiguration
    private let stagingDirectory: URL
    private let fileManager: FileManager
    /// Guards every mutable field below; delegate callbacks arrive on a background queue.
    private let lock = NSLock()
    private var session: URLSession?
    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private var destinations: [UUID: URL] = [:]
    private var resumeData: [UUID: Data] = [:]
    private var handler: (@Sendable (Event) -> Void)?

    public init(
        configuration: URLSessionConfiguration = .background(
            withIdentifier: BackgroundDownloadTransport.sessionIdentifier
        ),
        stagingDirectory: URL,
        fileManager: FileManager = .default
    ) {
        self.configuration = configuration
        self.stagingDirectory = stagingDirectory
        self.fileManager = fileManager
        super.init()
        self.configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.allowsCellularAccess = true
        configuration.waitsForConnectivity = true
    }

    /// Registers the single event sink used by the queue.
    public func setEventHandler(_ handler: @escaping @Sendable (Event) -> Void) {
        lock.withLock { self.handler = handler }
    }

    private func makeSessionLocked() -> URLSession {
        if let session { return session }
        let created = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        session = created
        return created
    }

    private func emit(_ event: Event) {
        let sink = lock.withLock { handler }
        sink?(event)
    }

    /// Starts (or resumes) a download, reusing resume data captured from an earlier attempt.
    public func start(id: UUID, url: URL, destination: URL) {
        try? fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let task: URLSessionDownloadTask = lock.withLock {
            destinations[id] = destination
            let session = makeSessionLocked()
            let created: URLSessionDownloadTask
            if let data = resumeData.removeValue(forKey: id) {
                created = session.downloadTask(withResumeData: data)
            } else {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3_600)
                request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
                created = session.downloadTask(with: request)
            }
            created.taskDescription = id.uuidString
            tasks[id] = created
            return created
        }
        task.resume()
    }

    /// Pauses a transfer. Resume data is captured from the completion delegate and replayed
    /// by the next ``start(id:url:destination:)`` call for the same identifier.
    public func pause(id: UUID) {
        let task = lock.withLock { tasks.removeValue(forKey: id) }
        guard let task else { return }
        task.cancel(byProducingResumeData: { [weak self] data in
            guard let self, let data else { return }
            self.lock.withLock { self.resumeData[id] = data }
            self.emit(.paused(id: id, resumeData: data))
        })
    }

    public func cancel(id: UUID) {
        let task = lock.withLock { tasks.removeValue(forKey: id) }
        task?.cancel()
        lock.withLock {
            resumeData.removeValue(forKey: id)
            destinations.removeValue(forKey: id)
        }
    }

    /// Whether a resume token exists for the given transfer.
    public func hasResumeData(for id: UUID) -> Bool {
        lock.withLock { resumeData[id] != nil }
    }

    private func handleProgress(id: UUID, received: Int64, expected: Int64) {
        emit(.progress(id: id, received: received, expected: expected > 0 ? expected : nil))
    }

    private func handleFinished(id: UUID, temporaryURL: URL) {
        let destination = lock.withLock {
            tasks.removeValue(forKey: id)
            resumeData.removeValue(forKey: id)
            return destinations[id] ?? stagingDirectory.appendingPathComponent(temporaryURL.lastPathComponent)
        }
        do {
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
            emit(.finished(id: id, fileURL: destination))
        } catch {
            emit(.failed(id: id, error: error.localizedDescription, resumeData: nil))
        }
    }

    private func handleFailure(id: UUID, error: any Error, resumeData data: Data?) {
        // A cancelled task reports `NSURLErrorCancelled`; that is a pause, not a failure.
        let wasCancelled = (error as? URLError)?.code == .cancelled
            || (error as NSError).code == NSURLErrorCancelled
        let stillTracked = lock.withLock { () -> Bool in
            let tracked = tasks.removeValue(forKey: id) != nil
            if let data { resumeData[id] = data }
            return tracked
        }
        guard !wasCancelled, stillTracked || data != nil else { return }
        emit(.failed(id: id, error: error.localizedDescription, resumeData: data))
    }
}

extension BackgroundDownloadTransport: URLSessionDownloadDelegate, URLSessionTaskDelegate {
    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(RedirectHeaderPolicy.applying(to: request, from: response.url))
    }

    public nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // `UIKit` lives above this module, so the app observes this notification to release
        // the snapshot completion handler iOS handed it at relaunch.
        NotificationCenter.default.post(
            name: .backgroundDownloadSessionDidFinishEvents,
            object: session.configuration.identifier
        )
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let raw = downloadTask.taskDescription, let id = UUID(uuidString: raw) else { return }
        handleProgress(id: id, received: totalBytesWritten, expected: totalBytesExpectedToWrite)
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // The temporary file is deleted when this method returns, so copy it out synchronously.
        guard let raw = downloadTask.taskDescription, let id = UUID(uuidString: raw) else { return }
        let staged = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiBG-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            handleFailure(id: id, error: error, resumeData: nil)
            return
        }
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            try? FileManager.default.removeItem(at: staged)
            handleFailure(id: id, error: TransportError.httpStatus(response.statusCode), resumeData: nil)
            return
        }
        handleFinished(id: id, temporaryURL: staged)
    }

    public nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
    ) {
        guard let error, let raw = task.taskDescription, let id = UUID(uuidString: raw) else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        handleFailure(id: id, error: error, resumeData: resume)
    }
}

extension Notification.Name {
    /// Posted when a background download session finishes delivering all of its events.
    public static let backgroundDownloadSessionDidFinishEvents = Notification.Name(
        "KagiStore.backgroundDownloadSessionDidFinishEvents"
    )
}
