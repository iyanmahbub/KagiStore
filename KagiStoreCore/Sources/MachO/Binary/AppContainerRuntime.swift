// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Storage

/// Loads external `.app` bundles inside KagiStore's sandbox container so a Free Apple ID
/// profile can host more than the three-app device limit, mirroring how app containers
/// mounts guest apps without a separate installation slot.
/// Its immutable settings and `FileManager` operations are safe to use across actors.
public struct AppContainerRuntime: @unchecked Sendable {
    /// One container guest prepared on disk.
    public struct GuestApp: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let name: String
        public let bundleIdentifier: String
        public let version: String
        public let containerURL: URL
        public let executableName: String
        public let minimumOSVersion: String?
        public let clonedBundleIdentifier: String?

        public var executableURL: URL { containerURL.appendingPathComponent(executableName) }
        public var isReady: Bool { FileManager.default.fileExists(atPath: executableURL.path) }

        public init(
            id: UUID = UUID(),
            name: String,
            bundleIdentifier: String,
            version: String,
            containerURL: URL,
            executableName: String,
            minimumOSVersion: String? = nil,
            clonedBundleIdentifier: String? = nil
        ) {
            self.id = id
            self.name = name
            self.bundleIdentifier = bundleIdentifier
            self.version = version
            self.containerURL = containerURL
            self.executableName = executableName
            self.minimumOSVersion = minimumOSVersion
            self.clonedBundleIdentifier = clonedBundleIdentifier
        }
    }

    /// Persisted index for every guest installed into the sandbox root.
    public struct GuestIndex: Codable, Sendable, Equatable {
        public var guests: [RecordedGuest]

        public init(guests: [RecordedGuest] = []) {
            self.guests = guests
        }
    }

    public struct RecordedGuest: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var containerName: String
        public var bundleIdentifier: String
        public var name: String
        public var installedAt: Date

        public init(
            id: UUID = UUID(),
            containerName: String,
            bundleIdentifier: String,
            name: String,
            installedAt: Date = .now
        ) {
            self.id = id
            self.containerName = containerName
            self.bundleIdentifier = bundleIdentifier
            self.name = name
            self.installedAt = installedAt
        }
    }

    public enum SandboxError: LocalizedError, Equatable {
        case invalidArchive
        case missingInfoPlist
        case missingExecutable(String)
        case containerUnavailable
        case limitReached(Int)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: "The selected archive does not contain a Payload/*.app bundle."
            case .missingInfoPlist: "The guest app bundle does not contain an Info.plist."
            case .missingExecutable(let name): "The guest app is missing its main executable '\(name)'."
            case .containerUnavailable: "The sandbox container directory could not be created."
            case .limitReached(let limit): "The sandbox holds \(limit) guest apps; remove one before adding another."
            }
        }
    }

    /// Devices issuing a Free Apple ID profile are limited to three simultaneous app IDs.
    public static let freeAppleIDSideLoadLimit = 3
    /// Guest apps live under `Documents/VirtualSandbox/<uuid>/`.
    public static let containerFolderName = "VirtualSandbox"

    private let rootDirectory: URL
    private let fileManager: FileManager

    public init(rootDirectory: URL, fileManager: FileManager = .default) {
        self.rootDirectory = rootDirectory
        self.fileManager = fileManager
    }

    // MARK: - Install & inspect

    /// Unpacks `archiveURL` into a new guest container and returns its manifest.
    @discardableResult
    public func install(archiveURL: URL) throws -> GuestApp {
        recordSandboxEvent(
            stage: "archive-extraction-started",
            severity: .trace,
            summary: "Extracting an application archive into an isolated profile."
        )
        do {
            try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            let sandbox = fileManager.temporaryDirectory.appendingPathComponent(
                "KagiSandbox-\(UUID().uuidString)",
                isDirectory: true
            )
            defer { try? fileManager.removeItem(at: sandbox) }
            try ZipArchiveService.extractArchive(at: archiveURL, to: sandbox, fileManager: fileManager)
            guard let appBundle = sandbox.firstPayloadAppBundle(fileManager: fileManager) else {
                throw SandboxError.invalidArchive
            }
            let guest = try install(appBundleURL: appBundle)
            recordSandboxEvent(
                stage: "archive-extraction-completed",
                severity: .info,
                summary: "Application archive was installed into an isolated profile.",
                state: ["bundleIdentifier": guest.bundleIdentifier]
            )
            return guest
        } catch {
            recordSandboxFailure(error, stage: "archive-install-failed")
            throw error
        }
    }

    /// Copies an already-unpacked `.app` bundle into a guest container.
    @discardableResult
    public func install(appBundleURL: URL, cloneSuffix: String? = nil) throws -> GuestApp {
        recordSandboxEvent(
            stage: "guest-install-started",
            severity: .trace,
            summary: "Preparing an application bundle in its isolated profile."
        )
        do {
            let metadata = try appMetadata(for: appBundleURL)
            let containerID = UUID()
            let container = rootDirectory.appendingPathComponent(containerID.uuidString, isDirectory: true)
            do {
                let guest = try installAppBundle(
                    appBundleURL,
                    metadata: metadata,
                    containerID: containerID,
                    cloneSuffix: cloneSuffix
                )
                recordSandboxEvent(
                    stage: "guest-install-completed",
                    severity: .info,
                    summary: "Application bundle was placed in its isolated profile.",
                    state: ["bundleIdentifier": guest.bundleIdentifier]
                )
                return guest
            } catch {
                try? fileManager.removeItem(at: container)
                throw error
            }
        } catch {
            recordSandboxFailure(error, stage: "guest-install-failed")
            throw error
        }
    }

    private struct AppMetadata {
        let bundleIdentifier: String
        let displayName: String
        let version: String
        let executableName: String
        let minimumOSVersion: String?
    }

    private func appMetadata(for appBundleURL: URL) throws -> AppMetadata {
        guard let infoData = try? Data(contentsOf: appBundleURL.appendingPathComponent("Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(
                from: infoData,
                format: nil
              ) as? [String: Any] else {
            throw SandboxError.missingInfoPlist
        }
        let bundleIdentifier = (plist["CFBundleIdentifier"] as? String)
            ?? "guest.\(UUID().uuidString.prefix(8))"
        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? appBundleURL.deletingPathExtension().lastPathComponent
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? "1.0"
        guard let executableName = plist["CFBundleExecutable"] as? String, !executableName.isEmpty else {
            throw SandboxError.missingExecutable("CFBundleExecutable")
        }
        let executableURL = appBundleURL.appendingPathComponent(executableName)
        guard fileManager.fileExists(atPath: executableURL.path) else {
            throw SandboxError.missingExecutable(executableName)
        }
        return AppMetadata(
            bundleIdentifier: bundleIdentifier,
            displayName: displayName,
            version: version,
            executableName: executableName,
            minimumOSVersion: plist["MinimumOSVersion"] as? String
        )
    }

    private func installAppBundle(
        _ appBundleURL: URL,
        metadata: AppMetadata,
        containerID: UUID,
        cloneSuffix: String?
    ) throws -> GuestApp {
        let container = rootDirectory.appendingPathComponent(containerID.uuidString, isDirectory: true)
        try fileManager.createDirectory(at: container, withIntermediateDirectories: true)
        let destination = container.appendingPathComponent(appBundleURL.lastPathComponent, isDirectory: true)
        try fileManager.copyItem(at: appBundleURL, to: destination)

        var clonedBundleIdentifier: String?
        if let cloneSuffix, !cloneSuffix.isEmpty {
            clonedBundleIdentifier = try rewriteBundleIdentifier(
                in: destination,
                original: metadata.bundleIdentifier,
                suffix: cloneSuffix
            )
        }
        try recordGuest(
            RecordedGuest(
                id: containerID,
                containerName: containerID.uuidString,
                bundleIdentifier: clonedBundleIdentifier ?? metadata.bundleIdentifier,
                name: metadata.displayName
            )
        )
        return GuestApp(
            id: containerID,
            name: metadata.displayName,
            bundleIdentifier: metadata.bundleIdentifier,
            version: metadata.version,
            containerURL: destination,
            executableName: metadata.executableName,
            minimumOSVersion: metadata.minimumOSVersion,
            clonedBundleIdentifier: clonedBundleIdentifier
        )
    }

    // MARK: - Query & manage

    /// Enumerates installed guests from the persisted index.
    public func guests() -> [GuestApp] {
        let recorded = loadIndex().guests
        return recorded.compactMap { entry in
            let container = rootDirectory
                .appendingPathComponent(entry.containerName, isDirectory: true)
            guard let bundle = firstGuestAppBundle(in: container) else { return nil }
            guard let info = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
                  let executable = plist["CFBundleExecutable"] as? String else { return nil }
            return GuestApp(
                id: entry.id,
                name: entry.name,
                bundleIdentifier: entry.bundleIdentifier,
                version: (plist["CFBundleShortVersionString"] as? String) ?? "1.0",
                containerURL: bundle,
                executableName: executable,
                minimumOSVersion: plist["MinimumOSVersion"] as? String,
                clonedBundleIdentifier: entry.bundleIdentifier != (plist["CFBundleIdentifier"] as? String) ?
                                                                   plist["CFBundleIdentifier"] as?
                                                                   String : nil
            )
        }
    }

    public func removeGuest(id: UUID) throws {
        do {
            var index = loadIndex()
            index.guests.removeAll { $0.id == id }
            let container = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            if fileManager.fileExists(atPath: container.path) {
                try fileManager.removeItem(at: container)
            }
            try saveIndex(index)
            recordSandboxEvent(
                stage: "guest-removed",
                severity: .info,
                summary: "Application was removed from its isolated profile."
            )
        } catch {
            recordSandboxFailure(error, stage: "guest-removal-failed")
            throw error
        }
    }

    /// True when adding one more guest would exceed a Free Apple ID installation budget.
    public func exceedsFreeAppleIDBudget() -> Bool {
        guests().count >= Self.freeAppleIDSideLoadLimit
    }

    /// Remaining guest slots and the limit they come from.
    public struct Capacity: Sendable, Equatable {
        public let freeAppleIDSideLoadLimit: Int
        public let activeGuestCount: Int

        public var remainingSlots: Int { max(0, freeAppleIDSideLoadLimit - activeGuestCount) }
        public var canAcceptAnotherGuest: Bool { remainingSlots > 0 }

        public init(freeAppleIDSideLoadLimit: Int, activeGuestCount: Int) {
            self.freeAppleIDSideLoadLimit = freeAppleIDSideLoadLimit
            self.activeGuestCount = activeGuestCount
        }
    }

    /// Current occupancy of the virtual sandbox.
    public func capacity() -> Capacity {
        Capacity(freeAppleIDSideLoadLimit: Self.freeAppleIDSideLoadLimit, activeGuestCount: guests().count)
    }

    /// Bundle identifier a launcher should hand to the runtime, honoring any clone suffix.
    public func launchBundleIdentifier(for guest: GuestApp) -> String {
        guest.clonedBundleIdentifier ?? guest.bundleIdentifier
    }

    /// Guest metadata the app layer needs to build an app-container handoff URL.
    ///
    /// Launching is deliberately transport-agnostic here: the network module owns
    /// the `AppContainerBridge` URL schemes and depends on KagiStoreMachO, so this layer
    /// returns data instead of importing it.
    public func launchDescriptor(for guest: GuestApp) -> LaunchDescriptor {
        LaunchDescriptor(
            bundleIdentifier: launchBundleIdentifier(for: guest),
            containerURL: guest.containerURL,
            executableURL: guest.executableURL,
            isReady: guest.isReady
        )
    }

    /// Data required to launch a sandbox guest from the app layer.
    public struct LaunchDescriptor: Sendable, Equatable {
        public let bundleIdentifier: String
        public let containerURL: URL
        public let executableURL: URL
        public let isReady: Bool
    }

    // MARK: - Persistence

    private var indexURL: URL { rootDirectory.appendingPathComponent("guests.json") }

    private func loadIndex() -> GuestIndex {
        guard let data = try? Data(contentsOf: indexURL),
              let index = try? JSONDecoder().decode(GuestIndex.self, from: data) else {
            return GuestIndex()
        }
        return index
    }

    private func saveIndex(_ index: GuestIndex) throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(index)
        try data.write(to: indexURL, options: [.atomic, .completeFileProtection])
    }

    private func recordGuest(_ guest: RecordedGuest) throws {
        var index = loadIndex()
        index.guests.removeAll { $0.bundleIdentifier == guest.bundleIdentifier }
        index.guests.append(guest)
        try saveIndex(index)
    }

    static func rewriteIdentifier(in plist: inout [String: Any], original: String, suffix: String) -> String {
        let sanitized = suffix
            .replacingOccurrences(of: " ", with: "-")
            .lowercased()
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let cloned = "\(original).clone.\(sanitized.isEmpty ? "guest" : sanitized)"
        plist["CFBundleIdentifier"] = cloned
        return cloned
    }

    private func recordSandboxEvent(
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        state: [String: String] = [:]
    ) {
        Task {
            await DiagnosticLogger.shared.record(
                domain: .library,
                operation: "sandbox-container",
                stage: stage,
                severity: severity,
                humanSummary: summary,
                state: state
            )
        }
    }

    private func recordSandboxFailure(_ error: any Error, stage: String) {
        let nsError = error as NSError
        let errorCode = "\(nsError.domain):\(nsError.code)"
        let technicalDetail = error.localizedDescription
        Task {
            await DiagnosticLogger.shared.record(
                domain: .library,
                operation: "sandbox-container",
                stage: stage,
                severity: .error,
                errorCode: errorCode,
                humanSummary: "Isolated profile operation failed.",
                technicalDetail: technicalDetail
            )
        }
    }

    private func rewriteBundleIdentifier(in bundleURL: URL, original: String, suffix: String) throws -> String {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              var plist = try? PropertyListSerialization.propertyList(from: data,
                                                                      options: [.mutableContainersAndLeaves],
                                                                      format: nil) as? [String: Any] else {
            throw SandboxError.missingInfoPlist
        }
        let cloned = Self.rewriteIdentifier(in: &plist, original: original, suffix: suffix)
        let encoded = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try encoded.write(to: infoURL, options: .atomic)
        return cloned
    }
}

private extension AppContainerRuntime {
    func firstGuestAppBundle(in container: URL) -> URL? {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: container,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return contents.first { candidate in
            guard candidate.pathExtension.lowercased() == "app",
                  let values = try? candidate.resourceValues(forKeys: [.isDirectoryKey]) else { return false }
            return values.isDirectory == true
        }
    }
}
