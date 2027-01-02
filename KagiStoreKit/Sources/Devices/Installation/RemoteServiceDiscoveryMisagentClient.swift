//
//  RemoteServiceDiscoveryMisagentClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    import Network

    /// RSD lockdown-style Misagent client for provisioning-profile lifecycle.
    /// Profile bytes are passed through unchanged; KagiStore does not fabricate,
    /// resign, or silently alter an Apple-issued provisioning profile.
    public enum RemoteServiceDiscoveryMisagentClient {
        public enum MisagentError: Error, Equatable, Sendable {
            case wrongService
            case invalidProfile
            case invalidProfileIdentifier
            case malformedResponse
            case deviceRejected(UInt64)
        }

        public static let serviceName = "com.apple.misagent.shim.remote"
        public static let maximumProfileByteCount = 8 * 1_024 * 1_024
        public static let maximumReturnedProfiles = 128
        public static let maximumTotalReturnedProfileByteCount = 32 * 1_024 * 1_024

        public static func install(
            profileData: Data,
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws {
            guard !profileData.isEmpty,
                profileData.count <= maximumProfileByteCount
            else { throw MisagentError.invalidProfile }
            let response = try await send(
                request: makeInstallRequest(profileData: profileData),
                using: session,
                escrowBag: escrowBag
            )
            try validateSuccess(response)
        }

        public static func remove(
            profileIdentifier: String,
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws {
            guard !profileIdentifier.isEmpty, profileIdentifier.utf8.count <= 512,
                !profileIdentifier.contains("\0")
            else { throw MisagentError.invalidProfileIdentifier }
            let response = try await send(
                request: makeRemoveRequest(profileIdentifier: profileIdentifier),
                using: session,
                escrowBag: escrowBag
            )
            try validateSuccess(response)
        }

        /// Returns the raw profile payloads as received from Misagent. Parsing
        /// CMS/provisioning-profile contents is a separate verification concern.
        public static func copyAll(
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data? = nil
        ) async throws -> [Data] {
            let response = try await send(
                request: makeCopyAllRequest(),
                using: session,
                escrowBag: escrowBag
            )
            try validateSuccess(response)
            guard let payload = response["Payload"] as? [Data],
                payload.count <= maximumReturnedProfiles,
                payload.allSatisfy({ !$0.isEmpty && $0.count <= maximumProfileByteCount })
            else { throw MisagentError.malformedResponse }
            var totalBytes = 0
            for profile in payload {
                let (next, overflow) = totalBytes.addingReportingOverflow(profile.count)
                guard !overflow, next <= maximumTotalReturnedProfileByteCount else {
                    throw MisagentError.malformedResponse
                }
                totalBytes = next
            }
            return payload
        }

        static func makeInstallRequest(profileData: Data) -> [String: Any] {
            [
                "MessageType": "Install",
                "Profile": profileData,
                "ProfileType": "Provisioning",
            ]
        }

        static func makeRemoveRequest(profileIdentifier: String) -> [String: Any] {
            [
                "MessageType": "Remove",
                "ProfileID": profileIdentifier,
                "ProfileType": "Provisioning",
            ]
        }

        static func makeCopyAllRequest() -> [String: Any] {
            [
                "MessageType": "CopyAll",
                "ProfileType": "Provisioning",
            ]
        }

        static func validateSuccess(_ response: [String: Any]) throws {
            guard let rawStatus = response["Status"] as? NSNumber else {
                throw MisagentError.malformedResponse
            }
            let status = rawStatus.uint64Value
            guard status == 0 else { throw MisagentError.deviceRejected(status) }
        }

        private static func send(
            request: [String: Any],
            using session: RemoteServiceDiscoveryNetworkSession,
            escrowBag: Data?
        ) async throws -> [String: Any] {
            let plan: RemoteServiceDiscoveryConnectionPlan
            do {
                plan = try session.connectionPlan(for: serviceName)
            } catch {
                throw MisagentError.wrongService
            }
            guard plan.kind == .lockdownCheckin else { throw MisagentError.wrongService }
            let stream =
                try await RemoteServiceDiscoveryNetworkServiceConnector
                .connectLockdownService(using: plan, escrowBag: escrowBag)
            let service = RemoteServiceDiscoveryPlistService(stream: stream)
            do {
                try await plan.validateRoute()
                let response = try await service.sendReceive(request)
                try await plan.validateRoute()
                service.close()
                return response
            } catch {
                service.close()
                throw error
            }
        }
    }
#endif
