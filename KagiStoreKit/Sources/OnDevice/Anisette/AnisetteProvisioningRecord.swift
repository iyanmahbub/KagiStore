//
//  AnisetteProvisioningRecord.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Machine-identity provisioning state a server hands out for an anisette
/// endpoint. Both fields are opaque base64 blobs; they are secrets-adjacent
/// and live only in the credential vault, never in logs.
public struct AnisetteProvisioningRecord: Codable, Equatable, Sendable {
    public var identifierBase64: String
    public var adiPBBase64: String?

    public init(identifierBase64: String, adiPBBase64: String? = nil) {
        self.identifierBase64 = identifierBase64
        self.adiPBBase64 = adiPBBase64
    }
}
