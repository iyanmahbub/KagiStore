//
//  RemoteServiceDiscoveryDeviceSession.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

#if canImport(Network)
    /// High-level device operations bound to one route-authorized RSD session.
    /// Construction is only possible from a RemoteServiceDiscoveryNetworkSession,
    /// which itself is created by the authenticated route-authorization flow.
    public actor RemoteServiceDiscoveryDeviceSession {
        public enum SessionError: Error, Equatable, Sendable {
            case invalidBrowseResult
            case tooManyApplications
            case invalidBundleIdentifier
        }

        public nonisolated let deviceUDID: String
        public nonisolated let identifier: String
        private let session: RemoteServiceDiscoveryNetworkSession
        private let escrowBag: Data?

        public init(
            session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) {
            self.session = session
            self.deviceUDID = session.deviceUDID
            self.identifier = UUID().uuidString
            self.escrowBag = escrowBag
        }

        /// Checks the revocable CDTunnel route lease before the host reports the
        /// provider session as healthy. A retained object is not proof of a live route.
        public func validateRoute() async throws {
            try await session.validateRoute()
        }

        /// Reports only services actually advertised by this authenticated RSD
        /// catalogue. Installation requires both InstallationProxy and AFC staging.
        public func negotiatedCapabilities() async -> DeviceLinkCapabilities {
            do {
                try await session.validateRoute()
            } catch {
                return []
            }
            let hasInstallationProxy =
                (try? session.connectionPlan(
                    for: RemoteServiceDiscoveryInstallationProxyClient.serviceName)) != nil
            let hasAFC =
                (try? session.connectionPlan(
                    for: "com.apple.afc.shim.remote")) != nil
            var result: DeviceLinkCapabilities = []
            if hasInstallationProxy {
                result.formUnion([.listInstalledApps, .removeApplication])
            }
            if hasInstallationProxy && hasAFC {
                result.formUnion([.installPackage, .cancelInstall])
            }
            return result
        }

        /// Lists apps only after a complete InstallationProxy Browse response.
        /// A transport error is thrown; it is never converted into an empty list.
        public func installedApps() async throws -> DeviceAppListing {
            try await session.validateRoute()
            let entries =
                try await RemoteServiceDiscoveryInstallationProxyClient
                .browseInstalledApps(using: session, escrowBag: escrowBag)
            try await session.validateRoute()
            let apps = try Self.mapBrowseResults(entries)
            return .listed(
                DeviceListingPage(
                    provenance: DeviceListingProvenance(
                        deviceUDID: deviceUDID,
                        sessionIdentifier: identifier,
                        completeness: .complete
                    ),
                    apps: apps
                ))
        }

        @discardableResult
        public func installPackage(
            at url: URL,
            progress: (@Sendable (RemoteServiceDiscoveryInstallationProxyClient.Progress) -> Void)? = nil,
            stagingPath: (@Sendable (String?) async -> Void)? = nil
        ) async throws -> RemoteServiceDiscoveryInstallationProxyClient.InstallResult {
            try await session.validateRoute()
            let result = try await RemoteServiceDiscoveryInstallationProxyClient.install(
                packageURL: url,
                using: session,
                escrowBag: escrowBag,
                progress: progress,
                stagingPath: stagingPath
            )
            try await session.validateRoute()
            return result
        }

        /// Removes only KagiStore-generated UUID staging files recorded by
        /// the durable interrupted-install journal.
        public func removeStagedPackage(at remotePath: String) async throws {
            guard RemotePairingInstallRecoveryJournal.isSafeRemoteStagingPath(remotePath) else {
                throw RemoteServiceDiscoveryAFCUploadClient.UploadError.invalidRemotePath
            }
            try await session.validateRoute()
            let plan = try session.connectionPlan(for: "com.apple.afc.shim.remote")
            try await RemoteServiceDiscoveryAFCFileOperations.removeFile(
                at: remotePath, using: plan, escrowBag: escrowBag)
            try await session.validateRoute()
        }

        public func uninstall(bundleIdentifier: String) async throws {
            try await session.validateRoute()
            try await RemoteServiceDiscoveryInstallationProxyClient.uninstall(
                bundleIdentifier: bundleIdentifier,
                using: session,
                escrowBag: escrowBag
            )
            try await session.validateRoute()
        }

        public func archiveAppData(
            bundleIdentifier: String,
            access: AppDataAccess,
            to archiveURL: URL
        ) async throws -> [String] {
            try await session.validateRoute()
            let paths = try await RemoteServiceDiscoveryHouseArrestClient.archive(
                bundleIdentifier: bundleIdentifier,
                access: access,
                to: archiveURL,
                using: session,
                escrowBag: escrowBag)
            try await session.validateRoute()
            return paths
        }

        public func restoreAppData(
            bundleIdentifier: String,
            from archiveURL: URL
        ) async throws -> [String] {
            try await session.validateRoute()
            let paths = try await RemoteServiceDiscoveryHouseArrestClient.restore(
                bundleIdentifier: bundleIdentifier,
                from: archiveURL,
                using: session,
                escrowBag: escrowBag)
            try await session.validateRoute()
            return paths
        }

        public func provisioningProfiles() async throws -> [Data] {
            try await session.validateRoute()
            let profiles = try await RemoteServiceDiscoveryMisagentClient.copyAll(
                using: session, escrowBag: escrowBag
            )
            try await session.validateRoute()
            return profiles
        }

        public func installProvisioningProfile(_ profile: Data) async throws {
            try await session.validateRoute()
            try await RemoteServiceDiscoveryMisagentClient.install(
                profileData: profile, using: session, escrowBag: escrowBag
            )
            try await session.validateRoute()
        }

        public func removeProvisioningProfile(identifier: String) async throws {
            try await session.validateRoute()
            try await RemoteServiceDiscoveryMisagentClient.remove(
                profileIdentifier: identifier, using: session, escrowBag: escrowBag
            )
            try await session.validateRoute()
        }

        public func close() {
            session.close()
        }

        /// Performs complete provider teardown: close the RSD control stream,
        /// then revoke the authenticated CDTunnel/QUIC route and packet interface.
        public func closeAndRevokeRoute() async {
            session.close()
            await session.closeAuthenticatedRoute()
        }

        /// Pure browse-result normalization. Unknown fields are ignored; malformed
        /// identity rows are rejected rather than displayed as anonymous apps.
        static func mapBrowseResults(_ entries: [[String: Any]]) throws -> [DeviceAppRecord] {
            guard entries.count <= RemoteServiceDiscoveryInstallationProxyClient.maximumBrowseResults
            else { throw SessionError.tooManyApplications }

            var seen = Set<String>()
            var result: [DeviceAppRecord] = []
            result.reserveCapacity(entries.count)
            for entry in entries {
                guard let rawIdentifier = entry["CFBundleIdentifier"] as? String else {
                    throw SessionError.invalidBrowseResult
                }
                let bundleIdentifier = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bundleIdentifier.isEmpty, bundleIdentifier.utf8.count <= 512,
                    bundleIdentifier == rawIdentifier, !bundleIdentifier.contains("\0")
                else { throw SessionError.invalidBundleIdentifier }
                guard seen.insert(bundleIdentifier).inserted else { continue }

                let rawName =
                    (entry["CFBundleDisplayName"] as? String)
                    ?? (entry["CFBundleName"] as? String)
                    ?? bundleIdentifier
                let name = String(
                    String.UnicodeScalarView(
                        rawName.unicodeScalars.filter {
                            !CharacterSet.controlCharacters.contains($0)
                        }.prefix(160)
                    )
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                let buildVersion = (entry["CFBundleVersion"] as? String)
                    .map { String($0.prefix(80)) }
                let version =
                    (entry["CFBundleShortVersionString"] as? String)
                    ?? buildVersion
                    ?? ""
                result.append(
                    DeviceAppRecord(
                        bundleIdentifier: bundleIdentifier,
                        name: name.isEmpty ? bundleIdentifier : name,
                        versionString: String(version.prefix(80)),
                        buildVersion: buildVersion,
                        isSideloaded: false
                    ))
            }
            return result.sorted {
                $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending
            }
        }
    }
#endif
