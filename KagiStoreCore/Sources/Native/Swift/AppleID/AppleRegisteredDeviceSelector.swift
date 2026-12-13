// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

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

/// Chooses an iPhone or iPad from the Developer Portal device list without choosing Macs or Watches.
public enum AppleRegisteredDeviceSelector {
    public static func select(
        from devices: [AppleRegisteredDevice],
        preferredName: String,
        currentDeviceModel: String? = nil
    ) -> String? {
        let currentFamily = deviceFamily(in: currentDeviceModel ?? "")
        let supported = devices.compactMap { device -> (udid: String, name: String)? in
            guard let normalized = UDIDMatcher.normalizeUDID(device.udid),
                  UDIDMatcher.isSupportedUDID(normalized) else { return nil }
            let model = "\(device.deviceClass) \(device.name)".lowercased()
            guard let family = deviceFamily(in: model), currentFamily == nil || family == currentFamily else {
                return nil
            }
            return (normalized, device.name)
        }
        let preferred = supported.filter {
            !preferredName.isEmpty && $0.name.localizedCaseInsensitiveContains(preferredName)
        }
        if preferred.count == 1 { return preferred[0].udid }
        return supported.count == 1 ? supported.first?.udid : nil
    }

    private static func deviceFamily(in model: String) -> String? {
        let normalized = model.lowercased()
        if ["mac", "watch", "apple tv", "vision"].contains(where: { normalized.contains($0) }) { return nil }
        if normalized.contains("ipad") { return "ipad" }
        if normalized.contains("iphone") { return "iphone" }
        return nil
    }
}

public enum AppleIDDeviceUDIDResolver {
    public static func resolve(requestedUDID: String?, registeredUDID: String?) -> String? {
        for candidate in [requestedUDID, registeredUDID].compactMap({ $0 }) {
            guard let normalized = UDIDMatcher.normalizeUDID(candidate),
                  UDIDMatcher.isSupportedUDID(normalized) else { continue }
            return normalized
        }
        return nil
    }
}
