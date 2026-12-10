// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Storage

public extension AppContainerRuntime {
    // MARK: - Install & inspect

    /// Unpacks `archiveURL` into a new guest container and returns its manifest.
    @discardableResult
    func install(archiveURL: URL) throws -> GuestApp {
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
    func install(appBundleURL: URL, cloneSuffix: String? = nil) throws -> GuestApp {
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

    private func recordGuest(_ guest: RecordedGuest) throws {
        var index = loadIndex()
        index.guests.removeAll { $0.bundleIdentifier == guest.bundleIdentifier }
        index.guests.append(guest)
        try saveIndex(index)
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
    internal func firstGuestAppBundle(in container: URL) -> URL? {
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
