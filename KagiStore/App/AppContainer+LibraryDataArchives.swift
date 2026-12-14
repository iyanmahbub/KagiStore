// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftData

@MainActor
extension AppContainer {
    func deactivateLibraryData(for app: StoredLibraryApp, in context: ModelContext) throws -> String {
        let dataDirectory = libraryAppDataDirectory(for: app)
        let archive = try LibraryAppDataArchive.snapshot(
            directory: dataDirectory,
            bundleIdentifier: app.bundleIdentifier,
            metadata: [
                "id": app.id.uuidString,
                "name": app.name,
                "version": app.version,
                "signingIdentity": app.signingIdentityName ?? ""
            ]
        )
        let archiveDirectory = libraryAppDataArchivesDirectory
        try FileManager.default.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)
        let archiveURL = archiveDirectory.appendingPathComponent("\(app.id.uuidString).kgappdata")
        try archive.encoded().write(to: archiveURL, options: .atomic)
        _ = try LibraryAppDataArchive.decodeAndVerify(Data(contentsOf: archiveURL))
        let previousArchive = app.deactivatedDataArchiveURL
        app.deactivatedDataArchiveURL = archiveURL
        do {
            try context.save()
        } catch {
            app.deactivatedDataArchiveURL = previousArchive
            try? FileManager.default.removeItem(at: archiveURL)
            throw error
        }
        return "App data archived and verified. This Library entry is ready to deactivate."
    }

    func activateLibraryData(for app: StoredLibraryApp, in context: ModelContext) throws -> String {
        guard let archiveURL = LibraryArchiveURLResolver.resolve(app.deactivatedDataArchiveURL) else {
            throw KagiError.invalidInput("This Library app's deactivation archive is unavailable.")
        }
        let archive = try LibraryAppDataArchive.decodeAndVerify(Data(contentsOf: archiveURL))
        guard archive.payload.bundleIdentifier.caseInsensitiveCompare(app.bundleIdentifier) == .orderedSame else {
            throw LibraryAppDataArchive.ArchiveError.integrityCheckFailed
        }
        try archive.restoreAtomically(to: libraryAppDataDirectory(for: app))
        app.deactivatedDataArchiveURL = nil
        do {
            try context.save()
        } catch {
            app.deactivatedDataArchiveURL = archiveURL
            throw error
        }
        return "App data restored and verified. The saved signing identity remains selected for this app."
    }

    private var libraryAppDataArchivesDirectory: URL {
        documentsDirectory.appendingPathComponent("Library/DataArchives", isDirectory: true)
    }

    private func libraryAppDataDirectory(for app: StoredLibraryApp) -> URL {
        documentsDirectory
            .appendingPathComponent("Library/AppData", isDirectory: true)
            .appendingPathComponent(app.id.uuidString, isDirectory: true)
    }
}
