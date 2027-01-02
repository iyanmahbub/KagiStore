//
//  SigningBackendSelection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The four signing backends a configuration can select.
///
/// `Auto` is the default and is a router rather than a fourth engine: it inspects the
/// request, chooses Core, Native or Standard by declared capability, and records both
/// facts in the result. The historical `automatic` preference therefore migrates to
/// `Auto`, which is what it always meant.
public enum SigningBackendSelection: String, Codable, CaseIterable, Sendable {
    case auto
    case core
    case standard
    case native

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .core: return "Core"
        case .standard: return "Standard"
        case .native: return "Native"
        }
    }

    /// One line for a picker: what the backend is for, not what it is called.
    public var summary: String {
        switch self {
        case .auto:
            return "Chooses Core, Native or Standard for each package, and says why."
        case .core:
            return "Advanced preflight planner, per-target profile reconciliation, artifact safety and deep-verification orchestration."
        case .standard:
            return "Parser-and-CMS path; signs without the platform's signer."
        case .native:
            return "Signs with the platform's own facilities; shortest path."
        }
    }

    /// Historical `automatic` data becomes `Auto`. Unknown values stay invalid.
    public static func fromStoredValue(_ rawValue: String?) -> Self? {
        guard let rawValue else { return nil }
        if rawValue == "automatic" { return .auto }
        return Self(rawValue: rawValue)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let selection = Self.fromStoredValue(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unknown signing backend")
        }
        self = selection
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public func makeSigner(allowFallback: Bool = false) -> any CodeSigner {
        switch self {
        case .auto:
            return AutoSigner()
        case .core:
            return CoreSigner(allowStandardFallback: allowFallback)
        case .standard:
            return StandardSigner()
        case .native:
            return NativeSigner()
        }
    }
}
