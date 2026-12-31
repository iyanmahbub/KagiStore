//
//  RemoteServiceDiscoveryAFCFileOperations.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation
#if canImport(Network)
    import Network

    /// Small, serialized AFC file operations used to clean up staged IPA packages.
    /// This deliberately exposes only the operations required by KagiStore's
    /// install workflow; it is not a general AFC filesystem browser.
    public enum RemoteServiceDiscoveryAFCFileOperations {
        /// AFC_E_OBJECT_NOT_FOUND: removing an already-absent staging file is idempotent.
        public static let objectNotFoundStatus: UInt64 = 8

        public static func removalStatusIsComplete(_ status: UInt64) -> Bool {
            status == 0 || status == objectNotFoundStatus
        }

        public enum OperationError: Error, Equatable, Sendable {
            case wrongService
            case invalidRemotePath
            case malformedResponse
            case deviceRejected(UInt64)
        }

        public static func removeFile(
            at remotePath: String,
            using servicePlan: RemoteServiceDiscoveryConnectionPlan,
            escrowBag: Data? = nil
        ) async throws {
            guard servicePlan.serviceName == "com.apple.afc.shim.remote",
                servicePlan.kind == .lockdownCheckin
            else { throw OperationError.wrongService }
            try RemoteServiceDiscoveryAFCUploadClient.validateRemotePath(remotePath)

            let stream =
                try await RemoteServiceDiscoveryNetworkServiceConnector
                .connectLockdownService(using: servicePlan, escrowBag: escrowBag)
            defer { stream.close() }

            try await servicePlan.validateRoute()
            let request = AFCPacket(
                packetNumber: 0,
                operation: AFCPacketOperation.removePath.rawValue,
                payload: AFCPacketCodec.nullTerminatedString(remotePath)
            )
            try await stream.send(AFCPacketCodec.encode(request))

            let header = try await stream.receive(count: AFCPacketCodec.headerLength)
            let length = try AFCPacketCodec.packetLength(inHeader: header)
            var responseBytes = header
            if length > AFCPacketCodec.headerLength {
                responseBytes.append(try await stream.receive(count: length - AFCPacketCodec.headerLength))
            }
            let response = try AFCPacketCodec.decode(responseBytes)
            guard response.packetNumber == request.packetNumber,
                response.operation == AFCPacketOperation.status.rawValue,
                response.payload.count == MemoryLayout<UInt64>.size,
                let status = AFCPacketCodec.uint64(in: response.payload)
            else { throw OperationError.malformedResponse }
            guard removalStatusIsComplete(status) else {
                throw OperationError.deviceRejected(status)
            }
            try await servicePlan.validateRoute()
        }
    }
#endif
