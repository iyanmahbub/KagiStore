//
//  AppleRegisteredDeviceSelector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

/// A device returned by Apple's Developer Portal registration endpoint.
public struct AppleRegisteredDevice: Sendable, Equatable, Identifiable {
    public let udid: String
    public let name: String
    public let deviceClass: String

    public var id: String { udid }

    public init(udid: String, name: String, deviceClass: String) {
        self.udid = udid
        self.name = name
        self.deviceClass = deviceClass
    }
}

/// Selects a single supported iPhone/iPad registration, refusing ambiguous matches.
public enum AppleRegisteredDeviceSelector {
    public static func select(
        from devices: [AppleRegisteredDevice],
        preferredName: String,
        currentDeviceModel: String? = nil
    ) -> String? {
        let currentFamily = deviceFamily(in: currentDeviceModel ?? "")
        let supported = devices.compactMap { device -> (udid: String, name: String)? in
            guard let normalized = DeviceUDID.normalize(device.udid),
                DeviceUDID.isSupported(normalized)
            else { return nil }
            let description = "\(device.deviceClass) \(device.name)".lowercased()
            guard let family = deviceFamily(in: description),
                currentFamily == nil || family == currentFamily
            else { return nil }
            return (normalized, device.name)
        }
        let preferred = supported.filter {
            !preferredName.isEmpty && $0.name.localizedCaseInsensitiveContains(preferredName)
        }
        if preferred.count == 1 { return preferred[0].udid }
        return supported.count == 1 ? supported.first?.udid : nil
    }

    private static func deviceFamily(in model: String) -> String? {
        let value = model.lowercased()
        if ["mac", "watch", "apple tv", "vision"].contains(where: value.contains) { return nil }
        if value.contains("ipad") { return "ipad" }
        if value.contains("iphone") { return "iphone" }
        return nil
    }
}

public enum AppleIDDeviceUDIDResolver {
    public static func resolve(requestedUDID: String?, registeredUDID: String?) -> String? {
        for candidate in [requestedUDID, registeredUDID].compactMap({ $0 }) {
            guard let normalized = DeviceUDID.normalize(candidate),
                DeviceUDID.isSupported(normalized)
            else { continue }
            return normalized
        }
        return nil
    }
}

/// UDID shape handling local to device registration. This deliberately does not
/// duplicate provisioning-profile eligibility logic in the provisioning subsystem.
enum DeviceUDID {
    static func normalize(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        let upper = value.uppercased()
        let compact = String(upper.filter { !$0.isWhitespace && $0 != "-" })
        guard compact.range(of: "^[0-9A-F]+$", options: .regularExpression) != nil else {
            return upper
        }
        if compact.count == 24 {
            let split = compact.index(compact.startIndex, offsetBy: 8)
            return "\(compact[..<split])-\(compact[split...])"
        }
        return compact.count == 40 ? compact : upper
    }

    static func isSupported(_ value: String) -> Bool {
        value.range(of: "^[0-9A-F]{40}$", options: .regularExpression) != nil
            || value.range(of: "^[0-9A-F]{8}-[0-9A-F]{16}$", options: .regularExpression) != nil
    }
}
