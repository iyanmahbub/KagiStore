// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A read-only snapshot of one app bundle inside an externally selected Applications folder.
/// It deliberately carries metadata only and is never a library/signing/install queue item.
public struct GuestApplicationSnapshot: Identifiable, Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case snapshot
        case unreadable(String)
    }

    public let id: String
    public let bundleURL: URL
    public let displayName: String
    public let bundleIdentifier: String?
    public let marketingVersion: String?
    public let buildNumber: String?
    public let state: State

    public var isEligibleForMainSigningQueue: Bool { false }
    public var isEligibleForMainInstallationQueue: Bool { false }

    public init(
        bundleURL: URL,
        displayName: String,
        bundleIdentifier: String?,
        marketingVersion: String?,
        buildNumber: String?,
        state: State
    ) {
        self.id = bundleURL.standardizedFileURL.path
        self.bundleURL = bundleURL
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
        self.state = state
    }
}

/// Read-only result of a security-scoped Applications folder scan.
public struct GuestApplicationsScan: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case snapshot
        case staleBookmark
        case unreadable(String)
    }

    public let folderName: String
    public let state: State
    public let applications: [GuestApplicationSnapshot]

    public init(folderName: String, state: State, applications: [GuestApplicationSnapshot]) {
        self.folderName = folderName
        self.state = state
        self.applications = applications
    }
}

/// Resolves a user-selected security-scoped bookmark and reads only direct `.app` children.
/// No app-group container, guest index, signing store, or installation API is consulted.
public enum GuestApplicationsScanner {
    public static func makeBookmark(for folderURL: URL) throws -> Data {
        try folderURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    public static func scan(bookmarkData: Data) -> GuestApplicationsScan {
        var isStale = false
        guard let folderURL = try? URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return GuestApplicationsScan(folderName: "Applications", state: .unreadable("Bookmark could not be resolved."), applications: [])
        }
        guard !isStale else {
            return GuestApplicationsScan(folderName: folderURL.lastPathComponent, state: .staleBookmark, applications: [])
        }
        return scan(folderURL: folderURL)
    }

    /// Direct URL overload is useful for deterministic tests and callers that already hold
    /// an active security-scoped selection. Access is always ended if this call starts it.
    public static func scan(folderURL: URL) -> GuestApplicationsScan {
        let didStartAccess = folderURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess { folderURL.stopAccessingSecurityScopedResource() }
        }

        do {
            let rootValues = try folderURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
                return GuestApplicationsScan(
                    folderName: folderURL.lastPathComponent,
                    state: .unreadable("The selected Applications location is not a regular directory."),
                    applications: []
                )
            }
            let children = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            let applications = children
                .filter { $0.pathExtension.caseInsensitiveCompare("app") == .orderedSame }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                .map(snapshot)
            return GuestApplicationsScan(
                folderName: folderURL.lastPathComponent,
                state: .snapshot,
                applications: applications
            )
        } catch {
            return GuestApplicationsScan(
                folderName: folderURL.lastPathComponent,
                state: .unreadable(error.localizedDescription),
                applications: []
            )
        }
    }

    private static func snapshot(at bundleURL: URL) -> GuestApplicationSnapshot {
        do {
            let bundleValues = try bundleURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard bundleValues.isDirectory == true, bundleValues.isSymbolicLink != true else {
                throw ScanError.notRegularBundle
            }
            let infoURL = bundleURL.appendingPathComponent("Info.plist", isDirectory: false)
            let infoValues = try infoURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard infoValues.isRegularFile == true, infoValues.isSymbolicLink != true else {
                throw ScanError.missingInfoPlist
            }
            let data = try Data(contentsOf: infoURL, options: [.mappedIfSafe])
            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any] else {
                throw ScanError.invalidInfoPlist
            }
            let bundleIdentifier = (plist["CFBundleIdentifier"] as? String)?.nonEmptyTrimmed
            let name = (plist["CFBundleDisplayName"] as? String)?.nonEmptyTrimmed
                ?? (plist["CFBundleName"] as? String)?.nonEmptyTrimmed
                ?? bundleURL.deletingPathExtension().lastPathComponent
            guard bundleIdentifier != nil else { throw ScanError.missingBundleIdentifier }
            return GuestApplicationSnapshot(
                bundleURL: bundleURL,
                displayName: name,
                bundleIdentifier: bundleIdentifier,
                marketingVersion: (plist["CFBundleShortVersionString"] as? String)?.nonEmptyTrimmed,
                buildNumber: (plist["CFBundleVersion"] as? String)?.nonEmptyTrimmed,
                state: .snapshot
            )
        } catch {
            return GuestApplicationSnapshot(
                bundleURL: bundleURL,
                displayName: bundleURL.deletingPathExtension().lastPathComponent,
                bundleIdentifier: nil,
                marketingVersion: nil,
                buildNumber: nil,
                state: .unreadable(error.localizedDescription)
            )
        }
    }

    private enum ScanError: LocalizedError {
        case notRegularBundle
        case missingInfoPlist
        case invalidInfoPlist
        case missingBundleIdentifier

        var errorDescription: String? {
            switch self {
            case .notRegularBundle: "The app bundle is not a regular directory."
            case .missingInfoPlist: "Info.plist is missing or is not a regular file."
            case .invalidInfoPlist: "Info.plist could not be parsed."
            case .missingBundleIdentifier: "Info.plist does not contain a bundle identifier."
            }
        }
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
