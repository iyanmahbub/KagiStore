//
//  SigningPreset.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A named, storable signing configuration: which backend, whether an
/// unsupported capability may select another backend before execution, and
/// whether verification runs afterwards.
public struct SigningPreset: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var selection: SigningBackendSelection
    public var allowFallback: Bool
    public var verifyAfterSigning: Bool

    public init(
        id: UUID = UUID(), name: String,
        selection: SigningBackendSelection = .automatic,
        allowFallback: Bool = true,
        verifyAfterSigning: Bool = true
    ) {
        self.id = id
        self.name = name
        self.selection = selection
        self.allowFallback = allowFallback
        self.verifyAfterSigning = verifyAfterSigning
    }

    /// Only current backend selections with mandatory verification are applicable.
    public var isApplicable: Bool {
        SigningBackendSelection.allCases.contains(selection) && verifyAfterSigning
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let rawSelection = try container.decodeIfPresent(String.self, forKey: .selection)
        let decodedSelection = rawSelection.flatMap(SigningBackendSelection.init(rawValue:))
        let backendIsValid = decodedSelection != nil
        if let decodedSelection {
            selection = decodedSelection
        } else {
            // Keep malformed/removed backend presets visible for deletion,
            // but make them non-applicable instead of silently selecting a signer.
            selection = .automatic
        }
        allowFallback = try container.decodeIfPresent(Bool.self, forKey: .allowFallback) ?? false
        let storedVerification = try container.decodeIfPresent(
            Bool.self, forKey: .verifyAfterSigning) ?? false
        verifyAfterSigning = backendIsValid && storedVerification
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, selection, allowFallback, verifyAfterSigning
    }

    /// The configuration this preset stands for.
    public var configuration: SigningConfiguration {
        SigningConfiguration(
            selection: selection,
            allowFallback: allowFallback,
            verifyAfterSigning: verifyAfterSigning)
    }
}
