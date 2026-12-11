// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Persisted signing-backend preference with migration for the earlier identity labels.
public enum SigningEngineMode: String, Codable, CaseIterable, Sendable {
    case automatic
    case standard
    case native
    case core

    /// Core is active: it routes certificate signing through its Standard fallback boundary.
    public static let coreIsAvailable = true

    public init(persistedValue: String) {
        switch persistedValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "standard", "certificate":
            self = .standard
        case "native", "appleid", "fast native", "fastnative":
            self = .native
        case "core":
            self = .core
        default:
            self = .automatic
        }
    }

    /// Returns the preferred active engines, omitting identities the caller cannot use.
    public func preferenceOrder(
        coreIsActive: Bool,
        hasNativeIdentity: Bool,
        hasStandardIdentity: Bool
    ) -> [SigningEngineMode] {
        let proposed: [SigningEngineMode]
        switch self {
        case .automatic, .core:
            proposed = [.core, .native, .standard]
        case .native:
            proposed = [.native, .standard]
        case .standard:
            proposed = [.standard, .native]
        }
        return proposed.filter { engine in
            switch engine {
            case .core: coreIsActive && hasStandardIdentity
            case .native: hasNativeIdentity
            case .standard: hasStandardIdentity
            case .automatic: false
            }
        }
    }

    /// With fallback disabled, Auto uses its first eligible engine and explicit modes stay selected.
    public func signingPlan(
        coreIsActive: Bool,
        hasNativeIdentity: Bool,
        hasStandardIdentity: Bool,
        fallbackEnabled: Bool
    ) -> [SigningEngineMode] {
        let available = preferenceOrder(
            coreIsActive: coreIsActive,
            hasNativeIdentity: hasNativeIdentity,
            hasStandardIdentity: hasStandardIdentity
        )
        guard !fallbackEnabled else { return available }

        switch self {
        case .automatic:
            return Array(available.prefix(1))
        case .core, .native, .standard:
            // An explicit choice is never replaced with another engine while fallback is off.
            return [self]
        }
    }
}
