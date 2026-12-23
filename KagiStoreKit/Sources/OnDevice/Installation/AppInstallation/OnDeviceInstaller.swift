//
//  OnDeviceInstaller.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Where an install can run, and whether a given transport fits the
/// device in front of us. Method selection is pure comparison — the
/// transfer itself belongs to Installation.
public enum OnDeviceInstaller {
    public enum Method: String, Codable, CaseIterable, Sendable {
        case onDevice
        case localHTTPS
        case ota
        case pairedDevice
        case tunnel
        case altServer
    }

    /// Pick the first preferred method the environment offers.
    public static func select(
        preferred: [Method] = [
            .onDevice, .localHTTPS, .tunnel,
            .pairedDevice, .ota, .altServer,
        ],
        available: Set<Method>
    ) -> Method? {
        preferred.first { available.contains($0) }
    }

    /// A method needs at least one live transport; `ota` also needs
    /// a host that can serve the manifest.
    public func isCompatible(
        _ method: Method,
        transportsAvailable: Bool,
        manifestHostReachable: Bool
    ) -> Bool {
        guard transportsAvailable else { return false }
        if method == .ota { return manifestHostReachable }
        return true
    }
}
