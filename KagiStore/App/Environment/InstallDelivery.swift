import Foundation
import UIKit
import KagiStoreKit

/// App-level delivery wiring for the existing install channels. Signing and
/// validation remain in KagiStoreKit; this type only routes verified output.
enum EnvironmentDelivery {
    static func uniqueExportURL(named name: String, in directory: URL,
                                fileManager: FileManager = .default) -> URL {
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let requested = directory.appendingPathComponent(safeName)
        guard fileManager.fileExists(atPath: requested.path) else { return requested }
        let ext = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName = ext.isEmpty
                ? "\(stem)-\(suffix)"
                : "\(stem)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }

    static func deliver(url: URL, channel: InstallRequest.Channel,
                        workspace: URL, inspector: IPAInspector,
                        server: InstallServer? = nil) async throws {
        switch channel {
        case .export:
            let exports = workspace.appendingPathComponent("Exports", isDirectory: true)
            try FileManager.default.createDirectory(at: exports,
                                                    withIntermediateDirectories: true)
            let destination = uniqueExportURL(named: url.lastPathComponent,
                                              in: exports)
            // Never overwrite a prior export: a later signed build can have
            // the same name while still representing user-owned output.
            try FileManager.default.copyItem(at: url, to: destination)
        case .tunnel:
            throw InstallFailure.channelUnavailable(
                "Pair a device in Tools → Pairing to install over the tunnel.")
        case .ota:
            let link = try await LocalInstallDelivery.deliver(
                url: url, inspector: inspector, server: server)
            await MainActor.run {
                AppEnvironment.shared.lastInstallLink = link
            }
        }
    }
}

/// Performs the OTA handoff using the single on-device install server.
enum LocalInstallDelivery {
    @discardableResult
    static func deliver(url: URL, inspector: IPAInspector,
                        server: InstallServer?) async throws -> URL {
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
              let manifestLink = InstallServer.manifestURL(token: token) else {
            throw InstallFailure.channelUnavailable(
                "The local install server could not build its URLs.")
        }
        let manifest = OTAManifest.make(bundleIdentifier: info.bundleIdentifier,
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
        server.serve(InstallServer.ServedPackage(packageURL: url,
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
        await MainActor.run {
            UIApplication.shared.open(link)
        }
        return link
    }
}
