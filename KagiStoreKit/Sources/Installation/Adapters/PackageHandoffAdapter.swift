//
//  PackageHandoffAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The concrete handoff routes: a package leaves KagiStore through a documented system
/// interface, and a returned package comes back the same way.
///
/// The adapter's whole job is to refuse things. It will not hand over a package whose bytes
/// were never hashed, it will not produce a link for an interface that has no link, and it
/// never reports a handoff as an installation — the most it says is that a package left.
public struct PackageHandoffAdapter: InstallMethodAdapter {
    public let route: InstallationRouteID
    public let stage: InstallRouteStage
    public let handoff: InstallHandoffCapability

    public init(
        route: InstallationRouteID,
        stage: InstallRouteStage,
        handoff: InstallHandoffCapability
    ) {
        self.route = route
        self.stage = stage
        self.handoff = handoff
    }

    /// The routes this build actually hands packages over on.
    ///
    /// Handing a package to a signing app is the only first-installation route that needs no
    /// computer, and exporting or refreshing a signed package are the maintenance routes
    /// that move bytes. Everything else in the registry is delivered by Apple or by a
    /// transport, not by this adapter.
    public static let standard: [PackageHandoffAdapter] = [
        PackageHandoffAdapter(
            route: .onDeviceSignerHandoff,
            stage: .first,
            handoff: InstallHandoffCapability(
                interface: .shareSheet, sendsPackage: true, returnsPackage: true)),
        PackageHandoffAdapter(
            route: .exportIPA,
            stage: .subsequent,
            handoff: InstallHandoffCapability(
                interface: .files, sendsPackage: true, returnsPackage: false)),
        PackageHandoffAdapter(
            route: .ipswSignInstall,
            stage: .subsequent,
            handoff: InstallHandoffCapability(
                interface: .files, sendsPackage: true, returnsPackage: false)),
        PackageHandoffAdapter(
            route: .refreshInstalled,
            stage: .subsequent,
            handoff: InstallHandoffCapability(
                interface: .files, sendsPackage: true, returnsPackage: false)),
    ]

    public func assess(_ package: InstallMethodPackage, facts: DeviceFacts) -> InstallMethodVerdict {
        guard package.sha256?.isEmpty == false else {
            return .refused(
                "This package has no measured SHA-256, so it is not handed to another app.")
        }
        guard handoff.isConsistent else {
            return .refused("This route names an interface that cannot carry a package that way.")
        }
        switch stage {
        case .subsequent:
            // A subsequent installation signs here, so an unknown answer is not a yes:
            // only a confirmed identity and a confirmed profile let this route proceed.
            guard facts.hasSigningIdentity == true, facts.hasMatchingProfile == true else {
                var absent = [
                    "a signing identity imported into KagiStore",
                    "a provisioning profile that covers this bundle identifier",
                ]
                if facts.hasSigningIdentity == nil || facts.hasMatchingProfile == nil {
                    absent.append("a check of what this device currently holds")
                }
                return .missing(absent)
            }
            return .ready
        case .first:
            // A first installation through this route needs a signer; the facts may say
            // "unknown", which is a question for the user rather than a refusal.
            guard let signer = facts.hasExistingSignerApp else {
                return .missing(["whether a signing app is already on this device"])
            }
            return signer
                ? .ready
                : .refused(
                    "No signing app is installed, and this route hands the package to one.")
        }
    }

    /// Only interfaces that carry a URL produce one. The share sheet and the files
    /// document picker are presentations, not links, so this answers `nil` for them rather
    /// than inventing an address.
    public func handoffURL(
        for package: InstallMethodPackage,
        facts: DeviceFacts
    ) async throws -> URL? {
        switch assess(package, facts: facts) {
        case .ready:
            return nil
        case let .missing(reasons):
            throw InstallMethodError.notReady(reasons)
        case let .refused(reason):
            throw InstallMethodError.notReady([reason])
        }
    }
}

public extension Array where Element == PackageHandoffAdapter {
    /// The adapter for a route, when this build has one.
    func adapter(for route: InstallationRouteID) -> PackageHandoffAdapter? {
        first { $0.route == route }
    }
}
