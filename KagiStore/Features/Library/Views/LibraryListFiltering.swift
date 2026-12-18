// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage

struct LibraryAppFilterSnapshot: Sendable {
    let id: UUID
    let index: Int
    let name: String
    let bundleIdentifier: String
    let version: String
    let originKind: String
    let isArchived: Bool
    let pendingUpdateArchiveRelativePath: String?
    let pendingUpdateVersion: String?
    let signingIdentityName: String?
    let addedAt: Date
    let expirationDate: Date?
    let signedCertificateID: UUID?
    let isFairPlayEncrypted: Bool
    let archiveURL: URL?
    let originalArchiveURL: URL?
    let archiveRelativePath: String?
    let originalArchiveRelativePath: String?
}

struct LibraryCatalogVersionSnapshot: Sendable {
    let bundleIdentifier: String
    let version: String
}

struct LibraryFilterResult: Sendable {
    let filteredIDs: [UUID]
    let orderedIDs: [UUID]
    let affectedIDs: [UUID]
    let archiveIDs: Set<UUID>
    let updateCount: Int
}

enum LibraryListFiltering {
    static func filter(
        apps: [LibraryAppFilterSnapshot],
        catalog: [LibraryCatalogVersionSnapshot],
        invalidCertificateIDs: Set<UUID>,
        selectedFilter: String,
        searchText: String,
        sortByName: Bool,
        now: Date
    ) -> LibraryFilterResult {
        guard !Task.isCancelled else { return emptyResult }
        let availableUpdates = updateIDs(for: apps, catalog: catalog)
        guard !Task.isCancelled else { return emptyResult }
        let matching = matchingApps(apps, filter: selectedFilter, query: searchText, updates: availableUpdates)
        let ordered = order(matching, byName: sortByName)
        let affected = affectedApps(apps, invalidCertificateIDs: invalidCertificateIDs, now: now)
        let archives = archiveIDs(for: apps)
        return LibraryFilterResult(
            filteredIDs: matching.map(\.id),
            orderedIDs: ordered.map(\.id),
            affectedIDs: affected.map(\.id),
            archiveIDs: archives,
            updateCount: availableUpdates.count
        )
    }

    private static var emptyResult: LibraryFilterResult {
        LibraryFilterResult(filteredIDs: [], orderedIDs: [], affectedIDs: [], archiveIDs: [], updateCount: 0)
    }

    private static func updateIDs(
        for apps: [LibraryAppFilterSnapshot],
        catalog: [LibraryCatalogVersionSnapshot]
    ) -> Set<UUID> {
        Set(apps.compactMap { app -> UUID? in
            guard !Task.isCancelled else { return nil }
            let baseIdentifier = (app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier)
                .lowercased()
            let hasCatalogUpdate = catalog.contains { candidate in
                candidate.bundleIdentifier.caseInsensitiveCompare(baseIdentifier) == .orderedSame
                    && PreSignValidator.compareVersions(app.version, isLessThan: candidate.version)
            }
            let hasRetainedUpdate = app.pendingUpdateVersion != nil
                && app.pendingUpdateArchiveRelativePath.map {
                    LibraryArchiveURLResolver.resolve(relativePath: $0) != nil
                } == true
            return hasRetainedUpdate || hasCatalogUpdate ? app.id : nil
        })
    }

    private static func matchingApps(
        _ apps: [LibraryAppFilterSnapshot],
        filter: String,
        query: String,
        updates: Set<UUID>
    ) -> [LibraryAppFilterSnapshot] {
        apps.filter { app in
            guard !Task.isCancelled else { return false }
            let matchesBucket: Bool
            switch filter {
            case "All": matchesBucket = true
            case "Installed", "Signed": matchesBucket = app.originKind == "signed"
            case "Archived": matchesBucket = app.isArchived
            case "Containers": matchesBucket = false
            case "Imported": matchesBucket = app.originKind == "imported"
            case "Updates": matchesBucket = updates.contains(app.id)
            default: matchesBucket = true
            }
            let matchesSearch = query.isEmpty
                || app.name.localizedCaseInsensitiveContains(query)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(query)
                || app.version.localizedCaseInsensitiveContains(query)
                || (app.signingIdentityName?.localizedCaseInsensitiveContains(query) ?? false)
            return matchesBucket && matchesSearch
        }
    }

    private static func order(_ apps: [LibraryAppFilterSnapshot], byName: Bool) -> [LibraryAppFilterSnapshot] {
        apps.sorted { left, right in
            if byName {
                let order = left.name.localizedStandardCompare(right.name)
                return order == .orderedSame ? left.index < right.index : order == .orderedAscending
            }
            return left.addedAt == right.addedAt ? left.index < right.index : left.addedAt > right.addedAt
        }
    }

    private static func affectedApps(
        _ apps: [LibraryAppFilterSnapshot],
        invalidCertificateIDs: Set<UUID>,
        now: Date
    ) -> [LibraryAppFilterSnapshot] {
        apps.filter { app in
            guard !Task.isCancelled, app.originKind == "signed" else { return false }
            if let expirationDate = app.expirationDate, expirationDate.timeIntervalSince(now) <= 2 * 86_400 {
                return true
            }
            return app.signedCertificateID.map(invalidCertificateIDs.contains) == true
        }
    }

    private static func archiveIDs(for apps: [LibraryAppFilterSnapshot]) -> Set<UUID> {
        Set(apps.compactMap { app -> UUID? in
            guard !Task.isCancelled,
                  ["imported", "downloaded"].contains(app.originKind), !app.isFairPlayEncrypted,
                  let archive = resolvedArchive(for: app),
                  FileManager.default.fileExists(atPath: archive.path) else { return nil }
            return app.id
        })
    }

    private static func resolvedArchive(for app: LibraryAppFilterSnapshot) -> URL? {
        resolveArchiveReference(
            app.archiveURL,
            currentArchiveURL: app.archiveURL,
            originalArchiveURL: app.originalArchiveURL,
            archiveRelativePath: app.archiveRelativePath,
            originalArchiveRelativePath: app.originalArchiveRelativePath
        ) ?? resolveArchiveReference(
            app.originalArchiveURL,
            currentArchiveURL: app.archiveURL,
            originalArchiveURL: app.originalArchiveURL,
            archiveRelativePath: app.archiveRelativePath,
            originalArchiveRelativePath: app.originalArchiveRelativePath
        )
    }

    private static func resolveArchiveReference(
        _ storedURL: URL?,
        currentArchiveURL: URL?,
        originalArchiveURL: URL?,
        archiveRelativePath: String?,
        originalArchiveRelativePath: String?
    ) -> URL? {
        if let storedURL {
            if storedURL == currentArchiveURL,
               let current = LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath) {
                return current
            }
            if storedURL == originalArchiveURL,
               let original = LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath) {
                return original
            }
            return LibraryArchiveURLResolver.resolve(storedURL)
        }
        return LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath)
    }
}

extension LibraryView {
    var libraryListInputSignature: Int {
        var hasher = Hasher()
        for app in apps {
            hasher.combine(app.id)
            hasher.combine(app.name)
            hasher.combine(app.bundleIdentifier)
            hasher.combine(app.version)
            hasher.combine(app.originKind)
            hasher.combine(app.addedAt)
            hasher.combine(app.expirationDate)
            hasher.combine(app.signedCertificateID)
            hasher.combine(app.pendingUpdateVersion)
            hasher.combine(app.pendingUpdateArchiveRelativePath)
            hasher.combine(app.archiveRelativePath)
            hasher.combine(app.originalArchiveRelativePath)
            hasher.combine(app.archiveURL)
            hasher.combine(app.originalArchiveURL)
            hasher.combine(app.deactivatedDataArchiveURL)
            hasher.combine(app.isFairPlayEncrypted)
            hasher.combine(app.signingIdentityName)
        }
        for app in discoverApps {
            hasher.combine(app.bundleIdentifier)
            hasher.combine(app.version)
            hasher.combine(app.updatedAt)
        }
        for certificate in certificates {
            hasher.combine(certificate.id)
            hasher.combine(certificate.ocspStatusRaw)
        }
        hasher.combine(selectedFilter.rawValue)
        hasher.combine(searchText)
        hasher.combine(sortByName)
        return hasher.finalize()
    }

    @MainActor
    func rebuildLibraryLists() async {
        let snapshots = apps.enumerated().map { index, app in
            LibraryAppFilterSnapshot(
                id: app.id,
                index: index,
                name: app.name,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                originKind: app.originKind,
                isArchived: app.deactivatedDataArchiveURL != nil,
                pendingUpdateArchiveRelativePath: app.pendingUpdateArchiveRelativePath,
                pendingUpdateVersion: app.pendingUpdateVersion,
                signingIdentityName: app.signingIdentityName,
                addedAt: app.addedAt,
                expirationDate: app.expirationDate,
                signedCertificateID: app.signedCertificateID,
                isFairPlayEncrypted: app.isFairPlayEncrypted,
                archiveURL: app.archiveURL,
                originalArchiveURL: app.originalArchiveURL,
                archiveRelativePath: app.archiveRelativePath,
                originalArchiveRelativePath: app.originalArchiveRelativePath
            )
        }
        let catalog = discoverApps.map {
            LibraryCatalogVersionSnapshot(bundleIdentifier: $0.bundleIdentifier, version: $0.version)
        }
        let invalidCertificateIDs = Set(certificates.filter { !$0.revocationStatus.isUsableForSigning }.map(\.id))
        let filter = selectedFilter.rawValue
        let text = searchText
        let sortNames = sortByName
        let now = Date.now
        let filteringTask = Task.detached(priority: .utility) {
            LibraryListFiltering.filter(
                apps: snapshots,
                catalog: catalog,
                invalidCertificateIDs: invalidCertificateIDs,
                selectedFilter: filter,
                searchText: text,
                sortByName: sortNames,
                now: now
            )
        }
        let result = await withTaskCancellationHandler {
            await filteringTask.value
        } onCancel: {
            filteringTask.cancel()
        }
        guard !Task.isCancelled else { return }
        let appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        cachedFilteredApps = result.filteredIDs.compactMap { appsByID[$0] }
        cachedOrderedApps = result.orderedIDs.compactMap { appsByID[$0] }
        cachedAffectedSignedApps = result.affectedIDs.compactMap { appsByID[$0] }
        availableArchiveAppIDs = result.archiveIDs
        availableUpdateCount = result.updateCount
    }
}
