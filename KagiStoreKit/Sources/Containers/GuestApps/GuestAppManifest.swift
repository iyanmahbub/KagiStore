//
//  GuestAppManifest.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What an installed guest app is: the bundle it presents, the host
/// that runs it, and the container it lives in.
public struct GuestAppManifest: Codable, Hashable, Sendable, Identifiable {
    public let bundleIdentifier: String
    public var displayName: String
    public let hostContainer: String
    public var version: String

    public var id: String { bundleIdentifier }

    public init(
        bundleIdentifier: String, displayName: String,
        hostContainer: String, version: String = "1.0"
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.hostContainer = hostContainer
        self.version = version
    }
}
