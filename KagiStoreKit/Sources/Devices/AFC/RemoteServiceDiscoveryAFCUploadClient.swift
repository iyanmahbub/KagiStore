//
//  RemoteServiceDiscoveryAFCUploadClient.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    import Network

    /// Uploads a package to the device's advertised AFC staging service.
    ///
    /// Each lane opens its own TCP connection and completes RSDCheckin before AFC
    /// packets are sent. This is file transfer only: it does not install the IPA,
    /// invoke InstallationProxy, or claim that the device accepted the package.
    public enum RemoteServiceDiscoveryAFCUploadClient {
        public enum UploadError: Error, Equatable, Sendable {
            case wrongService
            case invalidRemotePath
            case invalidFile
        }

        public static func validateRemotePath(_ path: String) throws {
            guard path.hasPrefix("/"), path.utf8.count <= 4_096,
                !path.contains("\0"),
                !path.split(separator: "/", omittingEmptySubsequences: false)
                    .contains(where: { $0 == "." || $0 == ".." })
            else {
                throw UploadError.invalidRemotePath
            }
        }

        /// Opens the exact advertised AFC service for each upload lane, checks each
        /// connection in, then runs the bounded AFC uploader. All sockets close on
        /// success or failure.
        @discardableResult
        public static func upload(
            localURL: URL,
            remotePath: String,
            using servicePlan: RemoteServiceDiscoveryConnectionPlan,
            availableConnections: Int = ParallelAFCUploadPlan.maximumLanes,
            escrowBag: Data? = nil,
            progress: (@Sendable (Int, Int) -> Void)? = nil
        ) async throws -> Int {
            guard servicePlan.serviceName == "com.apple.afc.shim.remote",
                servicePlan.kind == .lockdownCheckin
            else {
                throw UploadError.wrongService
            }
            try validateRemotePath(remotePath)

            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: localURL.path)
            } catch {
                throw UploadError.invalidFile
            }
            guard let fileSize = attributes[.size] as? NSNumber,
                fileSize.int64Value > 0,
                fileSize.int64Value <= Int64(Int.max)
            else {
                throw UploadError.invalidFile
            }

            let plan = try ParallelAFCUploadPlan(
                fileSize: Int(fileSize.int64Value),
                availableConnections: availableConnections
            )
            var streams: [NetworkAFCStreamConnection] = []
            streams.reserveCapacity(plan.lanes.count)

            do {
                for _ in plan.lanes {
                    let stream =
                        try await RemoteServiceDiscoveryNetworkServiceConnector
                        .connectLockdownService(using: servicePlan, escrowBag: escrowBag)
                    streams.append(stream)
                }
                let uploader = try ParallelAFCUploader(
                    plan: plan,
                    remotePath: remotePath,
                    connections: streams
                )
                try await servicePlan.validateRoute()
                let uploaded = try await uploader.upload(localURL: localURL) { completed in
                    progress?(completed, plan.fileSize)
                }
                try await servicePlan.validateRoute()
                streams.forEach { $0.close() }
                return uploaded
            } catch {
                streams.forEach { $0.close() }
                throw error
            }
        }
    }
#endif
