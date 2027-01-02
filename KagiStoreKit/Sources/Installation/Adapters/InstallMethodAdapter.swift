//
//  InstallMethodAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Which stage of a device's life a route belongs to.
///
/// The raw values are the ones the website registry and the release routing block use, so
/// there is one vocabulary rather than three that resemble each other.
public enum InstallRouteStage: String, Codable, Sendable, Hashable, CaseIterable {
    /// Can put the app on a device that does not have it.
    case first
    /// Runs inside the app: signing, exporting, refreshing, handing to a container.
    case subsequent
}

/// How a package crosses to another app, when a route hands one over.
///
/// The list is closed on purpose. A route names an interface this project implements; an
/// unlisted one is a route nobody wrote, not a route to be discovered at runtime. No
/// interface here is another app's URL scheme: none of them publishes one this project may
/// rely on.
public enum InstallHandoffInterface: String, Codable, Sendable, Hashable, CaseIterable {
    case xcode
    case appStoreConnect = "app-store-connect"
    case otaLink = "ota-link"
    case localOTA = "local-ota"
    case shareSheet = "share-sheet"
    case files
    case deviceTransport = "device-transport"
    case pairingImport = "pairing-import"
    case liveContainer = "livecontainer"
    case jit
}

/// What crossing a package means for one route: whether one leaves, whether one comes back.
public struct InstallHandoffCapability: Codable, Sendable, Hashable {
    public let interface: InstallHandoffInterface
    public let sendsPackage: Bool
    public let returnsPackage: Bool

    public init(
        interface: InstallHandoffInterface,
        sendsPackage: Bool,
        returnsPackage: Bool
    ) {
        self.interface = interface
        self.sendsPackage = sendsPackage
        self.returnsPackage = returnsPackage
    }

    /// The interfaces that can carry a package out, and the ones that can carry one back.
    /// A capability claiming otherwise is refused by the repository gate.
    public var isConsistent: Bool {
        if sendsPackage, !Self.sendingInterfaces.contains(interface) { return false }
        if returnsPackage, !Self.returningInterfaces.contains(interface) { return false }
        return true
    }

    public static let sendingInterfaces: Set<InstallHandoffInterface> = [
        .shareSheet, .files, .localOTA, .liveContainer, .deviceTransport,
    ]
    public static let returningInterfaces: Set<InstallHandoffInterface> = [.files, .shareSheet]
}

/// The package identity a route is asked to act on, measured rather than described.
public struct InstallMethodPackage: Codable, Sendable, Hashable {
    public let bundleIdentifier: String
    public let version: String
    public let build: String
    /// SHA-256 of the bytes the route will hand over. A route without one receives `nil`
    /// and must refuse: an unverified package is not an installable one.
    public let sha256: String?

    public init(bundleIdentifier: String, version: String, build: String, sha256: String?) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.build = build
        self.sha256 = sha256
    }
}

/// Judged, not guessed: what this adapter does with one package and one device.
public enum InstallMethodVerdict: Sendable, Hashable {
    /// The route can act now.
    case ready
    /// The route is right for this situation but something is missing.
    case missing([String])
    /// The route cannot act on this package at all.
    case refused(String)

    public var isReady: Bool { self == .ready }
}

/// A link or handoff route behind one protocol.
///
/// Implementations stay in the kit so the app can list a route without owning the logic
/// that decides whether it applies. Nothing in this contract reports installation: a route
/// prepares a package for another app or for iOS, and says so.
public protocol InstallMethodAdapter: Sendable {
    /// The route this adapter serves, using the identifier the site registry uses.
    var route: InstallationRouteID { get }
    var stage: InstallRouteStage { get }
    var handoff: InstallHandoffCapability { get }

    /// Whether this route applies to `package` on a device described by `facts`.
    func assess(_ package: InstallMethodPackage, facts: DeviceFacts) -> InstallMethodVerdict

    /// The URL or manifest to present, once the route applies. Returns nothing rather than
    /// a plausible-looking link when it does not apply.
    func handoffURL(for package: InstallMethodPackage, facts: DeviceFacts) async throws -> URL?
}

/// An adapter that tried to act and could not. The reasons are the user's next step, so
/// they are specific: which prerequisite, which interface, which package.
public enum InstallMethodError: Error, LocalizedError, Sendable, Equatable {
    case notReady([String])
    case unverifiedPackage
    case unsupportedInterface(InstallHandoffInterface)
    case noURL

    public var errorDescription: String? {
        switch self {
        case let .notReady(reasons):
            "This route cannot run yet: " + reasons.joined(separator: "; ")
        case .unverifiedPackage:
            "This package has no measured SHA-256, so KagiStore will not hand it to another app."
        case let .unsupportedInterface(interface):
            "This route names \(interface.rawValue), which cannot carry a package here."
        case .noURL:
            "This route produced no link, so there is nothing to open."
        }
    }
}
