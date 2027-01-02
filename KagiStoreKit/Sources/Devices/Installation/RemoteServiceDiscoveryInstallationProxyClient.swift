//
//  RemoteServiceDiscoveryInstallationProxyClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    import Network

    /// Clean-room client for the RSD lockdown-style InstallationProxy shim.
    /// Package bytes are staged with AFC, then InstallationProxy owns the actual
    /// install transaction and reports progress/status until Complete.
    public enum RemoteServiceDiscoveryInstallationProxyClient {
        public struct Progress: Sendable, Equatable {
            public let stage: String?
            public let percentComplete: Double?
        }

        public struct InstallResult: Sendable, Equatable {
            public let remotePackagePath: String
            public let bytesUploaded: Int
            public let completedAt: Date
            /// False means the install completed but AFC staging-file cleanup failed.
            public let stagingFileRemoved: Bool
        }

        public enum InstallError: Error, Equatable, Sendable {
            case wrongService
            case invalidPackage
            case invalidBundleIdentifier
            case deviceRejected(String)
            /// InstallationProxy may still be running after its command was sent,
            /// but the control channel ended before a terminal response arrived.
            case outcomeUnknown(String)
            case malformedProgress
            case completionNotReported
            case tooManyProgressResponses
        }

        public static let serviceName = "com.apple.mobile.installation_proxy.shim.remote"
        public static let maximumProgressResponses = 10_000
        public static let maximumBrowseResults = 100_000

        /// A cancelled caller cannot prove that the device has stopped using
        /// an IPA already created in AFC staging. Preserve the path for a later
        /// authenticated cleanup instead of unlinking it during cancellation.
        static func shouldPreserveRemoteStagingAfterFailure(
            _ error: Error,
            taskIsCancelled: Bool,
            installCommandWasSent: Bool = false
        ) -> Bool {
            if taskIsCancelled || error is CancellationError { return true }
            guard installCommandWasSent else { return false }
            // A device-reported rejection is a terminal install outcome. Any
            // transport, route, decoding, progress-limit or timeout failure after
            // sending Install leaves the device-side operation uncertain.
            if let installError = error as? InstallError,
                case .deviceRejected = installError
            {
                return false
            }
            return true
        }

        static func outcomeIsUnknown(_ error: Error) -> Bool {
            guard let installError = error as? InstallError,
                case .outcomeUnknown = installError
            else { return false }
            return true
        }

        static func makeInstallRequest(
            packagePath: String,
            clientOptions: [String: Any]
        ) -> [String: Any] {
            [
                "Command": "Install",
                "PackagePath": packagePath,
                "ClientOptions": clientOptions,
            ]
        }

        static func makeBrowseRequest() -> [String: Any] {
            [
                "Command": "Browse",
                "ClientOptions": [
                    "ApplicationType": "Any",
                    "ReturnAttributes": [
                        "CFBundleIdentifier", "CFBundleDisplayName",
                        "ApplicationType", "Path", "CFBundleVersion",
                        "CFBundleShortVersionString", "StaticDiskUsage", "DynamicDiskUsage",
                    ],
                ],
            ]
        }

        static func makeUninstallRequest(
            bundleIdentifier: String,
            clientOptions: [String: Any]
        ) -> [String: Any] {
            [
                "Command": "Uninstall",
                "ApplicationIdentifier": bundleIdentifier,
                "ClientOptions": clientOptions,
            ]
        }

        /// Uploads and installs a local IPA. The supplied RSD session must already
        /// be bound to the UDID in the trusted pairing record. InstallationProxy
        /// is the component that commits the install; AFC upload alone never does.
        public static func install(
            packageURL: URL,
            using session: RemoteServiceDiscoveryNetworkSession,
            clientOptions: [String: Any] = [:],
            availableAFCConnections: Int = ParallelAFCUploadPlan.maximumLanes,
            escrowBag: Data? = nil,
            progress: (@Sendable (Progress) -> Void)? = nil,
            stagingPath: (@Sendable (String?) async -> Void)? = nil
        ) async throws -> InstallResult {
            guard packageURL.isFileURL,
                packageURL.pathExtension.lowercased() == "ipa"
            else { throw InstallError.invalidPackage }

            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: packageURL.path)
            } catch {
                throw InstallError.invalidPackage
            }
            guard let size = attributes[.size] as? NSNumber,
                size.int64Value > 0, size.int64Value <= Int64(Int.max),
                (attributes[.type] as? FileAttributeType) != .typeDirectory
            else { throw InstallError.invalidPackage }

            let afcPlan: RemoteServiceDiscoveryConnectionPlan
            let installPlan: RemoteServiceDiscoveryConnectionPlan
            do {
                afcPlan = try session.connectionPlan(
                    for: "com.apple.afc.shim.remote"
                )
                installPlan = try session.connectionPlan(for: serviceName)
            } catch {
                throw InstallError.wrongService
            }
            guard afcPlan.kind == .lockdownCheckin,
                installPlan.kind == .lockdownCheckin
            else { throw InstallError.wrongService }

            try await afcPlan.validateRoute()
            try await installPlan.validateRoute()
            let remotePath = "/PublicStaging/KagiStore-\(UUID().uuidString).ipa"
            await stagingPath?(remotePath)
            let uploaded: Int
            do {
                uploaded = try await RemoteServiceDiscoveryAFCUploadClient.upload(
                    localURL: packageURL,
                    remotePath: remotePath,
                    using: afcPlan,
                    availableConnections: availableAFCConnections,
                    escrowBag: escrowBag
                ) { completed, total in
                    let fraction = total > 0 ? Double(completed) / Double(total) : 0
                    progress?(
                        Progress(
                            stage: "Uploading package",
                            percentComplete: min(max(fraction * 100, 0), 100)))
                }
            } catch {
                // Cancellation may arrive after the device has created the remote
                // staging file. Keep its path in the recovery journal instead of
                // racing an in-flight AFC write with a best-effort delete.
                if shouldPreserveRemoteStagingAfterFailure(error, taskIsCancelled: Task.isCancelled) {
                    throw error
                }
                do {
                    try await RemoteServiceDiscoveryAFCFileOperations.removeFile(
                        at: remotePath, using: afcPlan, escrowBag: escrowBag)
                    await stagingPath?(nil)
                } catch {}
                throw error
            }

            let serviceStream: NetworkAFCStreamConnection
            do {
                serviceStream =
                    try await RemoteServiceDiscoveryNetworkServiceConnector
                    .connectLockdownService(using: installPlan, escrowBag: escrowBag)
            } catch {
                // The upload is complete at this point. If cancellation interrupts
                // service connection, retain the staged path for later authenticated
                // cleanup rather than assuming the device no longer references it.
                if shouldPreserveRemoteStagingAfterFailure(error, taskIsCancelled: Task.isCancelled) {
                    throw error
                }
                do {
                    try await RemoteServiceDiscoveryAFCFileOperations.removeFile(
                        at: remotePath, using: afcPlan, escrowBag: escrowBag)
                    await stagingPath?(nil)
                } catch {}
                throw error
            }

            let plistService = RemoteServiceDiscoveryPlistService(stream: serviceStream)
            var installCommandWasSent = false
            do {
                try await installPlan.validateRoute()
                // Mark the operation uncertain before writing: a send failure
                // can occur after some or all command bytes reached the device.
                installCommandWasSent = true
                try await plistService.send(
                    makeInstallRequest(packagePath: remotePath, clientOptions: clientOptions)
                )
                var completed = false
                for _ in 0..<maximumProgressResponses {
                    try await installPlan.validateRoute()
                    let response = try await plistService.receive()
                    if let error = response["Error"] as? String, !error.isEmpty {
                        throw InstallError.deviceRejected(error)
                    }
                    let stage = response["Status"] as? String
                    let percent: Double?
                    if let rawPercent = response["PercentComplete"] as? NSNumber {
                        let value = rawPercent.doubleValue
                        guard value.isFinite, (0...100).contains(value) else {
                            throw InstallError.malformedProgress
                        }
                        percent = value
                    } else if response["PercentComplete"] == nil {
                        percent = nil
                    } else {
                        throw InstallError.malformedProgress
                    }
                    progress?(Progress(stage: stage, percentComplete: percent))
                    if stage == "Complete" {
                        completed = true
                        break
                    }
                }
                plistService.close()
                guard completed else { throw InstallError.completionNotReported }

                let removed: Bool
                do {
                    try await RemoteServiceDiscoveryAFCFileOperations.removeFile(
                        at: remotePath, using: afcPlan, escrowBag: escrowBag
                    )
                    removed = true
                    await stagingPath?(nil)
                } catch {
                    removed = false
                }
                return InstallResult(
                    remotePackagePath: remotePath,
                    bytesUploaded: uploaded,
                    completedAt: Date(),
                    stagingFileRemoved: removed
                )
            } catch {
                plistService.close()
                // Closing the control stream does not prove InstallationProxy has
                // stopped reading its package. Cancellation therefore preserves
                // the remote path in the durable journal; the next authenticated
                // session removes it before another install can begin.
                if shouldPreserveRemoteStagingAfterFailure(
                    error,
                    taskIsCancelled: Task.isCancelled,
                    installCommandWasSent: installCommandWasSent)
                {
                    // Once Install may have reached the device, a lost response is
                    // not a normal failure: InstallationProxy may still be using
                    // the staged IPA. Preserve that uncertainty across the provider
                    // boundary so recovery cannot delete the file or permit retry.
                    if installCommandWasSent && !(error is CancellationError) {
                        throw InstallError.outcomeUnknown(
                            String(error.localizedDescription.prefix(512)))
                    }
                    throw error
                }
                do {
                    try await RemoteServiceDiscoveryAFCFileOperations.removeFile(
                        at: remotePath, using: afcPlan, escrowBag: escrowBag)
                    await stagingPath?(nil)
                } catch {}
                throw error
            }
        }

        /// Enumerates installed applications using InstallationProxy Browse.
        /// The result is never interpreted as empty after a transport/protocol error.
        public static func browseInstalledApps(
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws -> [[String: Any]] {
            let plan = try session.connectionPlan(for: serviceName)
            guard plan.kind == .lockdownCheckin else { throw InstallError.wrongService }
            let stream =
                try await RemoteServiceDiscoveryNetworkServiceConnector
                .connectLockdownService(using: plan, escrowBag: escrowBag)
            let service = RemoteServiceDiscoveryPlistService(stream: stream)
            defer { service.close() }

            try await plan.validateRoute()
            try await service.send(makeBrowseRequest())
            var results: [[String: Any]] = []
            for _ in 0..<maximumProgressResponses {
                try await plan.validateRoute()
                let response = try await service.receive()
                if let error = response["Error"] as? String, !error.isEmpty {
                    throw InstallError.deviceRejected(error)
                }
                if let current = response["CurrentList"] {
                    guard let entries = current as? [[String: Any]],
                        entries.count <= maximumBrowseResults - results.count
                    else { throw InstallError.malformedProgress }
                    results.append(contentsOf: entries)
                }
                if response["Status"] as? String == "Complete" {
                    return results
                }
            }
            throw InstallError.tooManyProgressResponses
        }

        /// Removes an installed app by its exact bundle identifier.
        public static func uninstall(
            bundleIdentifier: String,
            using session: RemoteServiceDiscoveryNetworkSession,
            clientOptions: [String: Any] = [:],
            escrowBag: Data? = nil
        ) async throws {
            guard !bundleIdentifier.isEmpty, bundleIdentifier.utf8.count <= 512,
                !bundleIdentifier.contains("\0")
            else { throw InstallError.invalidBundleIdentifier }
            let plan = try session.connectionPlan(for: serviceName)
            guard plan.kind == .lockdownCheckin else { throw InstallError.wrongService }
            let stream =
                try await RemoteServiceDiscoveryNetworkServiceConnector
                .connectLockdownService(using: plan, escrowBag: escrowBag)
            let service = RemoteServiceDiscoveryPlistService(stream: stream)
            defer { service.close() }

            try await plan.validateRoute()
            try await service.send(
                makeUninstallRequest(bundleIdentifier: bundleIdentifier, clientOptions: clientOptions)
            )
            for _ in 0..<maximumProgressResponses {
                try await plan.validateRoute()
                let response = try await service.receive()
                if let error = response["Error"] as? String, !error.isEmpty {
                    throw InstallError.deviceRejected(error)
                }
                if response["Status"] as? String == "Complete" { return }
            }
            throw InstallError.completionNotReported
        }
    }
#endif
