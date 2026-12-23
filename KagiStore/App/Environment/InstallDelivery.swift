//
//  InstallDelivery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import UIKit
import KagiStoreKit

/// App-level delivery wiring for the existing install channels. Signing and
/// validation remain in KagiStoreKit; this type only routes verified output.
enum EnvironmentDelivery {
    static func uniqueExportURL(
        named name: String, in directory: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let requested = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: requested.path) else { return requested }
        let ext = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName =
                ext.isEmpty
                ? "\(stem)-\(suffix)"
                : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }

    static func exportsDirectory(documentsDirectory: URL) -> URL {
        documentsDirectory.appendingPathComponent("Exports", isDirectory: true)
    }

    static func deliver(
        url: URL, channel: InstallRequest.Channel,
        workspace: URL, inspector: IPAInspector,
        server: InstallServer? = nil
    ) async throws -> InstallDeliveryResult? {
        switch channel {
        case .export:
            let documents = FileManager.default.urls(
                for: .documentDirectory, in: .userDomainMask).first ?? workspace
            let exports = exportsDirectory(documentsDirectory: documents)
            try FileManager.default.createDirectory(
                at: exports,
                withIntermediateDirectories: true)
            let destination = uniqueExportURL(
                named: url.lastPathComponent,
                in: exports)
            // Never overwrite a prior export: a later signed build can have
            // the same name while still representing user-owned output.
            try FileManager.default.copyItem(at: url, to: destination)
            let digest = try InstallPipeline.artifactSHA256(at: destination)
            return .exported(destination, sha256: digest)
        case .tunnel:
            let availability = DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
                transportConfigured: false)
            throw InstallFailure.channelUnavailable(
                availability.message
                    + " Pairing-record import/export is not device pairing. Existing OTA and IPA export remain the iOS 17+ fallbacks.")
        case .ota:
            let (link, digest) = try await LocalInstallDelivery.deliver(
                url: url, inspector: inspector, server: server)
            await MainActor.run {
                AppEnvironment.shared.lastInstallLink = link
            }
            return .otaHandoffOpened(link, sha256: digest)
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
