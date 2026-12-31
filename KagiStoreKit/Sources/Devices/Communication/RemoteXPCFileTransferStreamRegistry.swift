//
//  RemoteXPCFileTransferStreamRegistry.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// Allocates monotonically increasing client-initiated HTTP/2 stream IDs for
/// RemoteXPC file-transfer descriptors. Stream IDs are never reused, including
/// after completion, and each allocation is correlated with the descriptor's
/// transfer identifier and declared byte count.
public struct RemoteXPCFileTransferStreamRegistry: Sendable, Equatable {
    public enum RegistryError: Error, Equatable, Sendable {
        case invalidDescriptor
        case duplicateTransferIdentifier(UInt64)
        case maximumConcurrentTransfersReached
        case streamIdentifierExhausted
        case unknownStream(UInt32)
    }

    public struct Allocation: Sendable, Equatable {
        public let streamIdentifier: UInt32
        public let transferIdentifier: UInt64
        public let byteCount: UInt64
    }

    public static let firstClientFileStreamIdentifier: UInt32 = 5
    public static let maximumConcurrentTransfers = 16
    public static let maximumStreamIdentifier: UInt32 = 0x7fff_ffff

    private var nextStreamIdentifier = firstClientFileStreamIdentifier
    private var streamIdentifiersExhausted = false
    private var allocations: [UInt32: Allocation] = [:]
    private var transferToStream: [UInt64: UInt32] = [:]

    public init() {}

    public var activeCount: Int { allocations.count }

    public mutating func allocate(
        for descriptor: RemoteXPCValue
    ) throws -> Allocation {
        guard case .fileTransfer(let transferIdentifier, let byteCount) = descriptor,
            byteCount > 0
        else {
            throw RegistryError.invalidDescriptor
        }
        guard transferToStream[transferIdentifier] == nil else {
            throw RegistryError.duplicateTransferIdentifier(transferIdentifier)
        }
        guard allocations.count < Self.maximumConcurrentTransfers else {
            throw RegistryError.maximumConcurrentTransfersReached
        }
        guard !streamIdentifiersExhausted,
            nextStreamIdentifier <= Self.maximumStreamIdentifier
        else {
            throw RegistryError.streamIdentifierExhausted
        }

        let allocation = Allocation(
            streamIdentifier: nextStreamIdentifier,
            transferIdentifier: transferIdentifier,
            byteCount: byteCount)
        allocations[nextStreamIdentifier] = allocation
        transferToStream[transferIdentifier] = nextStreamIdentifier

        if nextStreamIdentifier > Self.maximumStreamIdentifier - 2 {
            streamIdentifiersExhausted = true
        } else {
            nextStreamIdentifier += 2
        }
        return allocation
    }

    public func allocation(for streamIdentifier: UInt32) -> Allocation? {
        allocations[streamIdentifier]
    }

    public func streamIdentifier(for transferIdentifier: UInt64) -> UInt32? {
        transferToStream[transferIdentifier]
    }

    @discardableResult
    public mutating func complete(streamIdentifier: UInt32) throws -> Allocation {
        guard let allocation = allocations.removeValue(forKey: streamIdentifier) else {
            throw RegistryError.unknownStream(streamIdentifier)
        }
        transferToStream.removeValue(forKey: allocation.transferIdentifier)
        return allocation
    }
}
