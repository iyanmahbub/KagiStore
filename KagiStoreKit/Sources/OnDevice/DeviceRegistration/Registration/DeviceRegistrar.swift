//
//  DeviceRegistrar.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A device as it exists in the registration ledger: identifier,
/// display name, and where the registration currently stands.
public struct DeviceRegistrationRecord: Codable, Hashable, Sendable,
    Identifiable
{
    public enum Status: String, Codable, Sendable {
        case pending
        case registered
        case revoked
    }

    public let udid: String
    public var name: String
    public var status: Status
    public var registeredAt: Date?

    public var id: String { udid }

    public init(
        udid: String, name: String, status: Status = .pending,
        registeredAt: Date? = nil
    ) {
        self.udid = udid
        self.name = name
        self.status = status
        self.registeredAt = registeredAt
    }
}

/// Ledger operations over a record list; persistence is the caller's
/// concern.
public struct DeviceRegistrar: Sendable {
    public init() {}

    public func register(
        _ record: inout DeviceRegistrationRecord,
        at date: Date = Date()
    ) {
        record.status = .registered
        record.registeredAt = date
    }

    public func revoke(_ record: inout DeviceRegistrationRecord) {
        record.status = .revoked
    }

    /// Registrations usable for installation right now.
    public func active(in records: [DeviceRegistrationRecord]) -> [DeviceRegistrationRecord] {
        records.filter { $0.status == .registered }
    }
}
