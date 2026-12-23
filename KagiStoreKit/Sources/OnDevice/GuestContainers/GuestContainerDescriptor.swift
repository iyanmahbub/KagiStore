//
//  GuestContainerDescriptor.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Identity of a guest container hosted inside a companion container
/// app: what it is called, which bundle it pretends to be, and how
/// much room it may use.
public struct GuestContainerDescriptor: Codable, Hashable, Sendable,
    Identifiable
{
    public let identifier: String
    public var displayName: String
    public var hostBundleIdentifier: String
    public var capacityBytes: Int64?

    public var id: String { identifier }

    public init(
        identifier: String, displayName: String,
        hostBundleIdentifier: String,
        capacityBytes: Int64? = nil
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.hostBundleIdentifier = hostBundleIdentifier
        self.capacityBytes = capacityBytes
    }
}
