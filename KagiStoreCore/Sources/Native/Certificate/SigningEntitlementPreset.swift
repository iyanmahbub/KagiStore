// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Safe starting points for custom signing entitlements.
///
/// Every generated value is copied from the selected provisioning profile or from the
/// concrete App Groups the user already selected. The signing validator remains the
/// final authority and rejects any value the profile does not grant.
public enum SigningEntitlementPreset: String, CaseIterable, Identifiable, Sendable {
    case profileDefaults
    case appGroups
    case pushNotifications
    case associatedDomains
    case increasedMemoryLimit
    case jitAndNetworkTools
    case emulator
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .profileDefaults: "Profile Defaults"
        case .appGroups: "Selected App Groups"
        case .pushNotifications: "Push Notifications"
        case .associatedDomains: "Associated Domains"
        case .increasedMemoryLimit: "Increased Memory Limit"
        case .jitAndNetworkTools: "JIT & Network Tools"
        case .emulator: "Emulator (JIT + Memory)"
        case .custom: "Custom XML"
        }
    }

    /// Presets requiring profile claims are hidden unless the selected profile grants every required key.
    public static func available(profileData: Data?, selectedAppGroups: [String]) -> [Self] {
        guard let profileData,
              let profile = try? MobileProvisionParser.propertyList(from: profileData),
              let entitlements = profile["Entitlements"] as? [String: Any] else {
            return [.profileDefaults, .custom]
        }
        return allCases.filter { preset in
            switch preset {
            case .profileDefaults, .custom:
                return true
            case .appGroups:
                let authorized = Set(entitlements["com.apple.security.application-groups"] as? [String] ?? [])
                return !selectedAppGroups.isEmpty && Set(selectedAppGroups).isSubset(of: authorized)
            case .pushNotifications:
                return entitlements["aps-environment"] != nil
            case .associatedDomains:
                return !(entitlements["com.apple.developer.associated-domains"] as? [String] ?? []).isEmpty
            case .increasedMemoryLimit:
                return (entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool) == true
            case .jitAndNetworkTools:
                let hasJIT = (entitlements["get-task-allow"] as? Bool) == true
                let hasNetwork = (entitlements["com.apple.security.network.client"] as? Bool) == true
                    || (entitlements["com.apple.security.network.server"] as? Bool) == true
                return hasJIT && hasNetwork
            case .emulator:
                let hasJIT = (entitlements["get-task-allow"] as? Bool) == true
                let hasNetwork = (entitlements["com.apple.security.network.client"] as? Bool) == true
                    || (entitlements["com.apple.security.network.server"] as? Bool) == true
                return hasJIT && hasNetwork
                    && (entitlements["com.apple.developer.kernel.increased-memory-limit"] as? Bool) == true
            }
        }
    }

    public enum PresetError: LocalizedError, Equatable {
        case missingProfileValue(String)
        case noSelectedAppGroups
        case invalidPropertyList

        public var errorDescription: String? {
            switch self {
            case .missingProfileValue(let key):
                "The selected provisioning profile does not authorize \(key)."
            case .noSelectedAppGroups:
                "Select at least one profile-authorized App Group before applying this preset."
            case .invalidPropertyList:
                "The selected entitlement preset could not be encoded as a property list."
            }
        }
    }

    /// Builds XML from profile-authorized values. `.custom` leaves the editor unchanged.
    public func makeXML(profileData: Data, selectedAppGroups: [String]) throws -> String? {
        guard self != .custom else { return nil }
        guard self != .profileDefaults else { return "" }

        let profile = try MobileProvisionParser.propertyList(from: profileData)
        guard let authorized = profile["Entitlements"] as? [String: Any] else {
            throw PresetError.invalidPropertyList
        }

        let values = try authorizedValues(in: authorized, selectedAppGroups: selectedAppGroups)
        let data: Data
        do {
            data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        } catch {
            throw PresetError.invalidPropertyList
        }
        return String(data: data, encoding: .utf8)
    }

    private func authorizedValues(
        in entitlements: [String: Any],
        selectedAppGroups: [String]
    ) throws -> [String: Any] {
        switch self {
        case .profileDefaults, .custom:
            return [:]
        case .appGroups:
            let key = "com.apple.security.application-groups"
            let authorized = Set(entitlements[key] as? [String] ?? [])
            guard !selectedAppGroups.isEmpty, Set(selectedAppGroups).isSubset(of: authorized) else {
                throw PresetError.noSelectedAppGroups
            }
            return [key: selectedAppGroups]
        case .pushNotifications:
            guard let value = entitlements["aps-environment"] else {
                throw PresetError.missingProfileValue("push notifications")
            }
            return ["aps-environment": value]
        case .associatedDomains:
            guard let value = entitlements["com.apple.developer.associated-domains"] as? [String],
                  !value.isEmpty else {
                throw PresetError.missingProfileValue("associated domains")
            }
            return ["com.apple.developer.associated-domains": value]
        case .increasedMemoryLimit:
            let key = "com.apple.developer.kernel.increased-memory-limit"
            guard (entitlements[key] as? Bool) == true else {
                throw PresetError.missingProfileValue("increased memory limit")
            }
            return [key: true]
        case .jitAndNetworkTools:
            let keys = ["get-task-allow", "com.apple.security.network.client", "com.apple.security.network.server"]
            guard (entitlements["get-task-allow"] as? Bool) == true else {
                throw PresetError.missingProfileValue("JIT")
            }
            var values: [String: Any] = ["get-task-allow": true]
            for key in keys.dropFirst() where (entitlements[key] as? Bool) == true {
                values[key] = true
            }
            guard values.count > 1 else { throw PresetError.missingProfileValue("network access") }
            return values
        case .emulator:
            guard (entitlements["get-task-allow"] as? Bool) == true else {
                throw PresetError.missingProfileValue("JIT")
            }
            let memoryKey = "com.apple.developer.kernel.increased-memory-limit"
            guard (entitlements[memoryKey] as? Bool) == true else {
                throw PresetError.missingProfileValue("increased memory limit")
            }
            var values: [String: Any] = ["get-task-allow": true, memoryKey: true]
            for key in ["com.apple.security.network.client", "com.apple.security.network.server"]
                where (entitlements[key] as? Bool) == true {
                values[key] = true
            }
            guard values.count > 2 else { throw PresetError.missingProfileValue("network access") }
            return values
        }
    }
}
