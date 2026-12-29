//
//  ContainerIsolation.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What container isolation this build can and cannot do, stated once.
///
/// A screen that only says "unsupported" is as unhelpful as one that pretends.
/// The facts are narrow and worth spelling out, because the surrounding
/// ecosystem is full of claims that read like parity:
///
/// - Running a guest app's executable inside a host container needs a host
///   build carrying special entitlements, and it does not carry the guest's
///   entitlements across.
/// - Guest containers in that model are not sandboxed from each other: one
///   guest can read another's data.
/// - App extensions do not work for guests, because the system has no record of
///   the guest as an installed app, and each one would still consume an App ID.
/// - Codesigning is only bypassed where JIT is permitted; otherwise the guest is
///   signed with the host's certificate and its entitlements are not applied.
///
/// KagiStore ships none of that host machinery. What it can do is catalogue the
/// containers that exist and describe them; it cannot execute a guest and it
/// must not imply that doing so would make the guest an installed app.
public enum ContainerIsolation {
    /// Whether this build can execute a guest app inside a host container.
    public static let supportsGuestExecution = false

    /// One thing this build cannot do, with the reason.
    public struct Limitation: Hashable, Sendable {
        public let title: String
        public let detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    /// What the container subsystem actually does here.
    public static let supportedMechanics: [String] = [
        "Catalogue guest containers by descriptor: identifier, display name, host bundle identifier and capacity.",
        "Describe a container's host and capacity without reading the guest's data.",
        "Remove a descriptor you no longer want tracked, leaving the container itself untouched.",
    ]

    /// What it does not do, and why.
    public static let limitations: [Limitation] = [
        Limitation(
            title: "Running a guest inside a host container",
            detail: "That needs a host build carrying the entitlements a container app requires. "
                + "KagiStore does not ship one, so it cannot start a guest executable."),
        Limitation(
            title: "Sandboxing guests from each other",
            detail: "In that model guest containers are not isolated from one another: one guest "
                + "can read another's data. Treat a container as shared storage, not a boundary."),
        Limitation(
            title: "Guest entitlements",
            detail: "A guest's entitlements are not applied when it runs inside a host, so "
                + "capabilities it expects may be missing."),
        Limitation(
            title: "App extensions for guests",
            detail: "Extensions cannot be registered for a guest: the system has no record of it as "
                + "an installed app, and each extension would consume an App ID."),
        Limitation(
            title: "Skipping codesigning",
            detail: "Codesigning is only bypassed where JIT is permitted. Without it the guest is "
                + "signed with the host's certificate and keeps none of its own entitlements."),
    ]

    /// What a container descriptor proves, stated so no screen has to improvise.
    public static let stateNotice =
        "A container descriptor is a record of a container, not evidence that anything was "
        + "installed. Guest apps never enter the library lifecycle from here."

    /// Whether JIT is available, in words that stay honest when nobody knows.
    ///
    /// `nil` means the device has not reported a verdict — which is the normal
    /// case, since an app cannot grant itself the entitlement that would let it
    /// run code without signing.
    public static func jitDisclosure(deviceReportsJIT: Bool?) -> String {
        switch deviceReportsJIT {
        case .some(true):
            return "This device reports that it permits JIT. KagiStore can attach to a running "
                + "process only where the system allows it, and cannot enable JIT for another app."
        case .some(false):
            return "This device reports that JIT is not permitted. Packages must be signed to run; "
                + "there is no unattended way to bypass that."
        case .none:
            return "Whether this device permits JIT is unknown. An app cannot grant itself the JIT "
                + "entitlement, so absence of evidence is not availability."
        }
    }
}
