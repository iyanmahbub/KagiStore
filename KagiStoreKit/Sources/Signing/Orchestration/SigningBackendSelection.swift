//
//  SigningBackendSelection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The three signing engines a configuration can select. The former
/// `automatic` preference is migrated to Core, its original first choice.
public enum SigningBackendSelection: String, Codable, CaseIterable, Sendable {
    case core
    case standard
    case native

    public var displayName: String {
        switch self {
        case .core: return "Core"
        case .standard: return "Standard"
        case .native: return "Native"
        }
    }

    /// Only historical `automatic` data is accepted as Core. It is not a
    /// fourth engine or a user-visible selection; unknown values stay invalid.
    public static func fromStoredValue(_ rawValue: String?) -> Self? {
        guard let rawValue else { return nil }
        if rawValue == "automatic" { return .core }
        return Self(rawValue: rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let selection = Self.fromStoredValue(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unknown signing engine")
        }
        self = selection
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public func makeSigner(allowFallback: Bool = false) -> any CodeSigner {
        switch self {
        case .core:
            return CoreSigner(allowStandardFallback: allowFallback)
        case .standard:
            return StandardSigner()
        case .native:
            return NativeSigner()
        }
    }
}
