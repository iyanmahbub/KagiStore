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
    private struct RankedDevice {
        let normalizedUDID: String
        let priority: Int
    }

    public static func select(from devices: [AppleRegisteredDevice], preferredName: String) -> String? {
        let supported = devices.compactMap { device -> RankedDevice? in
            guard let normalized = UDIDMatcher.normalizeUDID(device.udid),
                  UDIDMatcher.isSupportedUDID(normalized) else { return nil }
            let model = "\(device.deviceClass) \(device.name)".lowercased()
            let excluded = ["mac", "watch", "apple tv", "vision"].contains { model.contains($0) }
            guard !excluded else { return nil }
            let knownMobile = ["iphone", "ipad"].contains { model.contains($0) }
            guard knownMobile else { return nil }
            let preferred = !preferredName.isEmpty
                && (device.name.localizedCaseInsensitiveCompare(preferredName) == .orderedSame
                    || device.name.localizedCaseInsensitiveContains(preferredName))
            return RankedDevice(
                normalizedUDID: normalized,
                priority: (preferred ? 2 : 0) + (knownMobile ? 1 : 0)
            )
        }
        return supported
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.normalizedUDID < $1.normalizedUDID
            }
            .first?.normalizedUDID
    }
}
