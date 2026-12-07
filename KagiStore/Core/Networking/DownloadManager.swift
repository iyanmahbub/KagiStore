// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import Foundation
import Observation

/// Lifecycle states exposed by the download queue.
enum DownloadStatus: String, Codable, Sendable {
    case queued, downloading, paused, completed, failed
}

/// Metadata for one locally managed package transfer.
struct ManagedDownload: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let remoteURL: URL
    let fileName: String
    var status: DownloadStatus
    var errorMessage: String?
    var localURL: URL?

    init(id: UUID = UUID(), name: String, remoteURL: URL, fileName: String? = nil, status: DownloadStatus = .queued) {
        self.id = id
        self.name = name
        self.remoteURL = remoteURL
        self.fileName = fileName ?? remoteURL.lastPathComponent
        self.status = status
    }
}

/// Schedules package and tweak downloads, persists queue state, and mirrors active work to Live Activities.
@MainActor @Observable
final class DownloadManager {
    private(set) var downloads: [ManagedDownload] = []
    private let fileManager: FileManager
    private let defaults: UserDefaults
    private let maximumConcurrentDownloads: Int
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    private let persistenceKey = "managed-downloads-v1"

    init(fileManager: FileManager = .default, defaults: UserDefaults = .standard, maximumConcurrentDownloads: Int = 3) {
        self.fileManager = fileManager
        self.defaults = defaults
        self.maximumConcurrentDownloads = max(1, maximumConcurrentDownloads)
        if let data = defaults.data(forKey: persistenceKey),
           let restored = try? JSONDecoder().decode([ManagedDownload].self, from: data) {
            downloads = restored.map { item in
                var item = item
                if item.status == .downloading { item.status = .queued }
                return item
            }
        }
        scheduleQueuedDownloads()
    }

    var activeCount: Int { downloads.filter { $0.status == .queued || $0.status == .downloading }.count }

    @discardableResult
    func enqueue(name: String, from url: URL, fileName: String? = nil) -> UUID {
        var entry = ManagedDownload(name: name, remoteURL: url, fileName: fileName)
        if URL(fileURLWithPath: entry.fileName).pathExtension.isEmpty {
            entry = ManagedDownload(id: entry.id, name: entry.name, remoteURL: entry.remoteURL, fileName: "\(entry.fileName).ipa")
        }
        downloads.append(entry)
        persist()
        scheduleQueuedDownloads()
        return entry.id
    }

    func pause(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .downloading || downloads[index].status == .queued else { return }
        downloads[index].status = .paused
        tasks[id]?.cancel()
        persist()
        updateActivity(for: downloads[index], status: "Paused", progress: 0)
    }

    func resume(_ id: UUID) {
        guard let index = index(for: id), downloads[index].status == .paused else { return }
        downloads[index].status = .queued
        persist()
        scheduleQueuedDownloads()
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        tasks[id] = nil
        downloads.removeAll { $0.id == id }
        persist()
        endActivity(id)
        scheduleQueuedDownloads()
    }

    private func scheduleQueuedDownloads() {
        while tasks.count < maximumConcurrentDownloads,
              let entry = downloads.first(where: { $0.status == .queued && tasks[$0.id] == nil }) {
            guard let index = index(for: entry.id) else { continue }
            downloads[index].status = .downloading
            let taskID = entry.id
            tasks[taskID] = Task { [weak self] in
                guard let self else { return }
                await self.performDownload(taskID)
            }
            updateActivity(for: downloads[index], status: "Downloading", progress: 0.05)
        }
        persist()
    }

    private func performDownload(_ id: UUID) async {
        guard let index = index(for: id) else { return }
        let entry = downloads[index]
        do {
            let (temporaryURL, _) = try await URLSession.shared.download(from: entry.remoteURL)
            try Task.checkCancellation()
            let imports = try importsDirectory()
            let destination = uniqueDestination(in: imports, name: entry.fileName)
            try fileManager.moveItem(at: temporaryURL, to: destination)
            guard let currentIndex = index(for: id) else { return }
            downloads[currentIndex].localURL = destination
            downloads[currentIndex].status = .completed
            downloads[currentIndex].errorMessage = nil
            updateActivity(for: downloads[currentIndex], status: "Complete", progress: 1)
            endActivity(id, after: 2)
        } catch is CancellationError {
            if let currentIndex = index(for: id), downloads[currentIndex].status != .paused {
                downloads[currentIndex].status = .failed
                downloads[currentIndex].errorMessage = "Download cancelled."
            }
        } catch {
            if let currentIndex = index(for: id) {
                downloads[currentIndex].status = .failed
                downloads[currentIndex].errorMessage = error.localizedDescription
                updateActivity(for: downloads[currentIndex], status: "Failed", progress: 0)
                endActivity(id, after: 2)
            }
        }
        tasks[id] = nil
        persist()
        scheduleQueuedDownloads()
    }

    private func importsDirectory() throws -> URL {
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = documents.appendingPathComponent("Imports", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func uniqueDestination(in directory: URL, name: String) -> URL {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let suffix = candidate.pathExtension
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(suffix)")
    }

    private func index(for id: UUID) -> Int? { downloads.firstIndex { $0.id == id } }

    private func persist() {
        guard let data = try? JSONEncoder().encode(downloads) else { return }
        defaults.set(data, forKey: persistenceKey)
    }

    private func updateActivity(for download: ManagedDownload, status: String, progress: Double) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = DownloadActivityAttributes(packageName: download.name, downloadID: download.id.uuidString)
        let state = DownloadActivityAttributes.ContentState(progress: progress, status: status)
        Task {
            if let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.attributes.downloadID == download.id.uuidString }) {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            } else if status == "Downloading" {
                _ = try? Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    private func endActivity(_ id: UUID, after seconds: UInt64 = 0) {
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(Int64(seconds))) }
            for activity in Activity<DownloadActivityAttributes>.activities where activity.attributes.downloadID == id.uuidString {
                await activity.end(nil, dismissalPolicy: .after(Date().addingTimeInterval(1)))
            }
        }
    }
}
