//
//  InstallDelivery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Darwin
import Foundation
import UIKit
import KagiStoreKit

/// App-level delivery wiring for the existing install channels. Signing and
/// validation remain in KagiStoreKit; this type only routes verified output.
enum EnvironmentDelivery {
    static func exportsDirectory(documentsDirectory: URL) -> URL {
        documentsDirectory.appendingPathComponent("Exports", isDirectory: true)
    }

    /// Copies into a same-directory temporary file, verifies the copied bytes,
    /// then publishes with an exclusive hard link. `link(2)` fails with EEXIST
    /// rather than replacing a concurrently-created export.
    static func exportAtomically(
        sourceURL: URL, named name: String, in directory: URL,
        fileManager: FileManager = .default
    ) throws -> (url: URL, sha256: String) {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        guard !safeName.isEmpty, safeName != ".", safeName != "..",
            safeName.lowercased().hasSuffix(".ipa")
        else {
            throw StoreError.preconditionFailed("The export filename is invalid.")
        }
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey, .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else {
            throw StoreError.preconditionFailed("The export destination is not a safe directory.")
        }
        let sourceValues = try sourceURL.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else {
            throw StoreError.preconditionFailed("The signed output is not a safe regular file.")
        }
        let sourceDigest = try InstallPipeline.artifactSHA256(at: sourceURL)
        let temporary = directory.appendingPathComponent(
            ".kagistore-export-\(UUID().uuidString).partial")
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.copyItem(at: sourceURL, to: temporary)
        let stagedValues = try temporary.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey,
        ])
        guard stagedValues.isRegularFile == true, stagedValues.isSymbolicLink != true,
            try InstallPipeline.artifactSHA256(at: temporary)
                .caseInsensitiveCompare(sourceDigest) == .orderedSame
        else {
            throw StoreError.preconditionFailed("The verified export copy did not match the signed artifact.")
        }
        // Freeze the verified inode before creating its public name; the export
        // and temporary entry are then the same already-hashed file.
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o444)],
            ofItemAtPath: temporary.path)

        let ext = (safeName as NSString).pathExtension
        let stem = (safeName as NSString).deletingPathExtension
        var suffix = 1
        while true {
            let candidateName = suffix == 1 ? safeName : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            let linkResult = temporary.path.withCString { sourcePath in
                candidate.path.withCString { destinationPath in
                    Darwin.link(sourcePath, destinationPath)
                }
            }
            if linkResult == 0 {
                // link(2) publishes the same read-only inode whose digest was
                // verified above, so there is no unverified post-publication stage.
                return (candidate, sourceDigest)
            }
            let linkError = errno
            guard linkError == EEXIST else {
                throw POSIXError(POSIXErrorCode(rawValue: linkError) ?? .EIO)
            }
            suffix += 1
        }
    }

    static func deliver(
        url: URL, request: InstallRequest, operationID: UUID,
        workspace: URL, inspector: IPAInspector,
        server: InstallServer? = nil,
        progress: InstallPipeline.InstallProgressReporter
    ) async throws -> InstallDeliveryResult? {
        switch request.channel {
        case .export:
            let documents =
                FileManager.default.urls(
                    for: .documentDirectory, in: .userDomainMask
                ).first ?? workspace
            let exports = exportsDirectory(documentsDirectory: documents)
            try FileManager.default.createDirectory(
                at: exports,
                withIntermediateDirectories: true)
            let exported = try exportAtomically(
                sourceURL: url,
                named: url.lastPathComponent,
                in: exports)
            return .exported(exported.url, sha256: exported.sha256)
        case .tunnel:
            let controller = RemotePairingPacketTunnelController()
            let deviceUDID = try await controller.activeDeviceUDID()
            if let requestedUDID = request.deviceUDID,
                deviceUDID.caseInsensitiveCompare(requestedUDID) != .orderedSame
            {
                throw InstallFailure.channelUnavailable(
                    "The authenticated provider session is connected to a different device than this install request.")
            }
            let packageInfo: AppBundleInfo
            do {
                packageInfo = try inspector.inspect(contentsOf: url)
            } catch {
                throw InstallFailure.invalidPackage(
                    "The signed IPA could not be inspected before device installation: "
                        + error.localizedDescription)
            }
            if let expectedIdentifier = request.expectedBundleIdentifier,
                expectedIdentifier != packageInfo.bundleIdentifier
            {
                throw InstallFailure.invalidPackage(
                    "The signed IPA bundle identifier changed before device installation.")
            }
            let expectedDigest = try InstallPipeline.artifactSHA256(at: url)
            try await controller.installPackage(
                at: url, deviceUDID: deviceUDID, operationID: operationID,
                bundleIdentifier: packageInfo.bundleIdentifier,
                expectedSHA256: expectedDigest
            ) { fraction, stage in
                progress.report(fraction, stage)
            }

            // InstallationProxy's Complete response is the end of its command,
            // not independent evidence that the intended app is now present.
            // Ask the same authenticated device for a complete listing before
            // returning a deviceInstalled receipt to the signing pipeline.
            let listing = await controller.installedApps(deviceUDID: deviceUDID)
            do {
                _ = try DeviceInstallVerification.verify(
                    listing: listing,
                    deviceUDID: deviceUDID,
                    bundleIdentifier: packageInfo.bundleIdentifier,
                    expectedVersion: packageInfo.versionString,
                    expectedBuildVersion: packageInfo.buildVersion)
            } catch {
                throw InstallFailure.deliveryFailed(
                    "The device completed the install request, but KagiStore could not verify "
                        + "\(packageInfo.bundleIdentifier) on that device: "
                        + String(error.localizedDescription.prefix(512))
                        + ". Check the device's app list before retrying.")
            }

            let finalDigest = try InstallPipeline.artifactSHA256(at: url)
            guard finalDigest == expectedDigest else {
                throw InstallFailure.deliveryFailed(
                    "The signed IPA changed while it was being installed on the device.")
            }
            let provenanceRecorded = await MainActor.run {
                AppEnvironment.shared.libraryStore.recordVerifiedInstall(
                    artifactURL: url,
                    deviceUDID: deviceUDID,
                    listing: listing,
                    bundleIdentifier: packageInfo.bundleIdentifier)
            }
            if !provenanceRecorded {
                StoreLog.shared.notice(
                    "install",
                    "Device installation was verified, but the matching Library build provenance could not be persisted.")
            }
            return .deviceInstalled(deviceUDID: deviceUDID, sha256: expectedDigest)
        case .ota:
            do {
                let (link, digest) = try await LocalInstallDelivery.deliver(
                    url: url, inspector: inspector, server: server)
                await MainActor.run {
                    AppEnvironment.shared.lastInstallLink = link
                }
                return .otaHandoffOpened(link, sha256: digest)
            } catch is CancellationError {
                throw CancellationError()
            } catch let otaError {
                if Task.isCancelled { throw CancellationError() }
                let documents =
                    FileManager.default.urls(
                        for: .documentDirectory, in: .userDomainMask
                    ).first ?? workspace
                let exports = exportsDirectory(documentsDirectory: documents)
                do {
                    try FileManager.default.createDirectory(
                        at: exports, withIntermediateDirectories: true)
                    let exported = try exportAtomically(
                        sourceURL: url, named: url.lastPathComponent, in: exports)
                    return .otaFallbackExported(
                        exported.url,
                        sha256: exported.sha256,
                        reason: otaError.localizedDescription)
                } catch let exportError {
                    throw InstallFailure.deliveryFailed(
                        "The OTA handoff failed (\(otaError.localizedDescription)); "
                            + "the verified Files export fallback also failed "
                            + "(\(exportError.localizedDescription)).")
                }
            }
        }
    }
}

/// Performs the OTA handoff using the single on-device install server.
enum LocalInstallDelivery {
    @discardableResult
    static func deliver(
        url: URL, inspector: IPAInspector,
        server: InstallServer?
    ) async throws -> (URL, String) {
        guard let server else {
            throw InstallFailure.channelUnavailable(
                "The local install server is not available.")
        }
        // iOS fetches the manifest over HTTPS and rejects an untrusted
        // certificate. Asking the same question the device will answer turns a
        // generic Safari network error into a fixable instruction.
        let trust = LocalInstallTrust.evaluate()
        guard trust.isTrusted else {
            throw InstallFailure.channelUnavailable(trust.message)
        }
        let packageData: Data
        do {
            packageData = try Data(contentsOf: url)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The signed package could not be read for serving: \(error.localizedDescription)")
        }
        let info: AppBundleInfo
        do {
            info = try inspector.inspect(packageData)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The signed package could not be inspected: \(error.localizedDescription)")
        }

        let token = InstallServer.ServedPackage.newToken()
        guard let packageLink = InstallServer.packageURL(token: token),
            let manifestLink = InstallServer.manifestURL(token: token)
        else {
            throw InstallFailure.channelUnavailable(
                "The local install server could not build its URLs.")
        }
        let manifest = OTAManifest.make(
            bundleIdentifier: info.bundleIdentifier,
            title: info.displayName,
            versionString: info.versionString,
            packageURL: packageLink)
        let identity: LocalInstallCA.ServerIdentity
        do {
            identity = try LocalInstallCA.serverIdentity()
            try server.start(identity: identity.identity)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The local install server could not start: \(error.localizedDescription)")
        }
        server.serve(
            InstallServer.ServedPackage(
                packageURL: url,
                manifestData: manifest.plist(),
                token: token))
        let link: URL
        do {
            link = try OTAManifest.installLink(manifestURL: manifestLink)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The itms-services link could not be built.")
        }
        StoreLog.shared.info("install", "Serving \(info.displayName) on loopback")
        let artifactDigest = InstallPipeline.artifactSHA256(of: packageData)
        let handoffOpened: Bool = await withCheckedContinuation { continuation in
            Task { @MainActor in
                UIApplication.shared.open(link, options: [:]) { didOpen in
                    continuation.resume(returning: didOpen)
                }
            }
        }
        guard handoffOpened else {
            throw InstallFailure.deliveryFailed(
                "iOS did not open the OTA installation handoff. The package remains available in the workspace for export.")
        }
        return (link, artifactDigest)
    }
}
