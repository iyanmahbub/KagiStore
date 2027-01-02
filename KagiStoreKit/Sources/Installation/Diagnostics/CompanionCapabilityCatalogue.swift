//
//  CompanionCapabilityCatalogue.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Every workflow this storefront family is expected to offer, and what this
/// build can actually do about each one.
///
/// Sideloading tools differ less in ideas than in where the work runs: sign on
/// the phone, sign on a computer, tunnel through a loopback server, run the
/// storefront inside a shell. Collecting the workflows into one catalogue keeps
/// that difference visible instead of letting a missing route look like a
/// missing feature. Each entry carries the state this build can honestly claim,
/// and the state it cannot is named rather than hidden.
public enum CompanionCapabilityCatalogue {
    /// How a workflow can run here.
    public enum Availability: String, CaseIterable, Sendable {
        /// Implemented in this app, on the device.
        case native
        /// Needs a companion process on a computer or a shell host that this
        /// build does not ship.
        case companion
        /// Needs one setup step on a computer, after which the phone is enough.
        case setupOnce
        /// The platform does not permit it for an app distributed this way.
        case restricted
    }

    public struct Workflow: Identifiable, Hashable, Sendable {
        public let id: String
        public let group: String
        public let title: String
        public let detail: String
        public let availability: Availability

        public init(
            id: String, group: String, title: String, detail: String,
            availability: Availability
        ) {
            self.id = id
            self.group = group
            self.title = title
            self.detail = detail
            self.availability = availability
        }
    }

    /// The groups, in the order a person meets them.
    public static let groups = [
        "Install", "Sources", "Signing", "Certificates", "Refresh", "Devices",
        "Tools", "Data",
    ]

    public static let workflows: [Workflow] = [
        // Install
        Workflow(
            id: "install-web-entry", group: "Install",
            title: "Install from the web without a computer",
            detail: "The site offers a route, the app performs it; the route's own limits apply.",
            availability: .native),
        Workflow(
            id: "install-ipa-files", group: "Install",
            title: "Install an IPA from Files, a link or the share sheet",
            detail: "Staged through the shared inbox and inspected before anything is signed.",
            availability: .native),
        Workflow(
            id: "install-source-app", group: "Install",
            title: "Install an app from a source",
            detail: "A source row is downloaded only when it publishes a SHA-256.",
            availability: .native),
        Workflow(
            id: "install-queue", group: "Install",
            title: "Queue several installs",
            detail: "One at a time, with progress and a reason for every stop.",
            availability: .native),
        Workflow(
            id: "install-other-device", group: "Install",
            title: "Install onto a second iPhone from this one",
            detail:
                "Uses the paired device's authenticated Packet Tunnel and RSD installation services. Apple must grant the Network Extension entitlement in the signed profile; otherwise the app refuses direct install and offers export or OTA handoff.",
            availability: .native),

        // Sources
        Workflow(
            id: "source-add-refresh", group: "Sources",
            title: "Add, refresh and search sources",
            detail: "Coalesced refresh with a cache and conditional requests.",
            availability: .native),
        Workflow(
            id: "source-news", group: "Sources",
            title: "Read news across every source",
            detail: "Ordered by publication date, duplicates collapsed.",
            availability: .native),
        Workflow(
            id: "source-import-bulk", group: "Sources",
            title: "Import a list of sources in one go",
            detail: "A JSON or text list, validated per entry; failures are reported per line.",
            availability: .native),
        Workflow(
            id: "source-export", group: "Sources",
            title: "Export sources to move elsewhere",
            detail: "A portable list, with no credentials in it.",
            availability: .native),

        // Signing
        Workflow(
            id: "sign-your-own", group: "Signing",
            title: "Sign with your own certificate and profile",
            detail: "Certificate, profile and entitlements are checked before signing starts.",
            availability: .native),
        Workflow(
            id: "sign-customize", group: "Signing",
            title: "Change name, icon, identifier, version or entitlements",
            detail: "Applied before signing; the original package is left untouched.",
            availability: .native),
        Workflow(
            id: "sign-tweaks", group: "Signing",
            title: "Add or remove tweaks",
            detail: "Injected frameworks are listed and verified, never assumed loaded.",
            availability: .native),
        Workflow(
            id: "sign-export", group: "Signing",
            title: "Export a signed package",
            detail: "Export is a file, not an installation; nothing is marked installed.",
            availability: .native),
        Workflow(
            id: "sign-batch", group: "Signing",
            title: "Sign a batch of packages",
            detail: "Each item reports its own outcome; a failure does not hide a success.",
            availability: .native),
        Workflow(
            id: "sign-per-app-account", group: "Signing",
            title: "Choose the Apple ID per app",
            detail: "One default account and an override per bundle identifier; signing an account out drops the pins that named it.",
            availability: .native),

        // Certificates
        Workflow(
            id: "cert-import-p12", group: "Certificates",
            title: "Import a .p12 with its profile",
            detail: "Stored in the Keychain; the private key never leaves the device.",
            availability: .native),
        Workflow(
            id: "cert-create-free", group: "Certificates",
            title: "Create a certificate with a free Apple Account",
            detail: "Seven-day profiles, renewed from the app before they expire.",
            availability: .native),
        Workflow(
            id: "cert-move-between-devices", group: "Certificates",
            title: "Move a certificate to another device",
            detail: "Exported deliberately by you, from the Keychain, one file at a time.",
            availability: .native),
        Workflow(
            id: "cert-shared", group: "Certificates",
            title: "Use someone else's shared certificate",
            detail: "Refused: an unaudited shared certificate can be revoked for every user at once.",
            availability: .restricted),

        // Refresh
        Workflow(
            id: "refresh-in-place", group: "Refresh",
            title: "Renew profiles without reinstalling",
            detail: "Only the profile is renewed; the app and its data stay put.",
            availability: .native),
        Workflow(
            id: "refresh-all", group: "Refresh",
            title: "Refresh everything before expiry",
            detail: "Runs in order, reports each app, and never changes a version.",
            availability: .native),
        Workflow(
            id: "refresh-background", group: "Refresh",
            title: "Refresh while the app is closed",
            detail: "Scheduled by the system when it decides to grant the time; a missed run is not a failure.",
            availability: .native),
        Workflow(
            id: "refresh-widget", group: "Refresh",
            title: "See the days left from the Home Screen",
            detail: "A snapshot written to the shared container, containing no credentials.",
            availability: .native),

        // Devices
        Workflow(
            id: "device-pair", group: "Devices",
            title: "Pair a device from the phone",
            detail:
                "On iOS 27 and later, the app hosts the computer-free RemotePairing Pair-Setup flow, pins the independently authenticated peer identity, and starts the authenticated session. Settings interoperability and background continuity still require physical-device verification.",
            availability: .native),
        Workflow(
            id: "device-pairing-file", group: "Devices",
            title: "Import a pairing file made on a computer",
            detail: "One setup step on a computer, then the phone is enough.",
            availability: .setupOnce),
        Workflow(
            id: "device-install-direct", group: "Devices",
            title: "Install straight to a paired device",
            detail:
                "The app includes the authenticated RemotePairing → TLS-PSK/CDTunnel → QUIC → RSD path and InstallationProxy operations. It is usable only when the peer is pinned and the installed Packet Tunnel extension has Apple's required Network Extension entitlement; physical-device interoperability remains unverified.",
            availability: .native),
        Workflow(
            id: "device-loopback", group: "Devices",
            title: "Loopback tunnel through the device",
            detail:
                "A Packet Tunnel provider is included and owns the authenticated CDTunnel/QUIC/RSD session. Activation depends on an Apple-signed profile carrying the Network Extension entitlement.",
            availability: .native),

        // Tools
        Workflow(
            id: "tools-jit", group: "Tools",
            title: "Enable JIT for an app",
            detail: "Only where the system permits it; an app cannot grant itself the entitlement.",
            availability: .restricted),
        Workflow(
            id: "tools-location", group: "Tools",
            title: "Preview a GPX route",
            detail: "Local simulation for development, not a device-wide override.",
            availability: .native),
        Workflow(
            id: "tools-inspect", group: "Tools",
            title: "Inspect a package before signing",
            detail: "Bundle, versions, architectures, entitlements, frameworks and profiles.",
            availability: .native),
        Workflow(
            id: "tools-diagnostics", group: "Tools",
            title: "Read diagnostics in plain language",
            detail: "Every failure carries a cause and, when known, the next step.",
            availability: .native),
        Workflow(
            id: "tools-container", group: "Tools",
            title: "Track guest containers",
            detail: "Descriptors only: this build does not execute a guest app.",
            availability: .restricted),
        Workflow(
            id: "tools-shell-host", group: "Tools",
            title: "Run the storefront inside a shell app",
            detail: "Needs a shell host (Python or a terminal) that this build does not embed.",
            availability: .companion),

        // Data
        Workflow(
            id: "data-backup", group: "Data",
            title: "Back up library state",
            detail:
                "The encrypted .kagivault carries sources, settings, signing identities and profiles, pairing records, appearance preferences, and persistent per-app tweak payload bytes with their target assignments and enabled state.",
            availability: .native),
        Workflow(
            id: "data-restore", group: "Data",
            title: "Restore a backup",
            detail:
                "Authenticates the encrypted vault, validates the bundle and pairing records, then restores content-addressed tweak payloads with their per-app assignments and enablement state. Unsafe paths or digest mismatches are refused.",
            availability: .native),
        Workflow(
            id: "data-history", group: "Data",
            title: "Keep an install and signing history",
            detail: "Append-only, with the evidence each row is based on.",
            availability: .native),
    ]

    public static func workflows(in group: String) -> [Workflow] {
        workflows.filter { $0.group == group }
    }

    public static func count(_ availability: Availability) -> Int {
        workflows.filter { $0.availability == availability }.count
    }

    /// One line for a summary card.
    public static var summary: String {
        "\(workflows.count) workflows · "
            + "\(count(.native)) on device · "
            + "\(count(.setupOnce)) after one computer step · "
            + "\(count(.companion)) need a companion · "
            + "\(count(.restricted)) the platform does not permit"
    }

    /// What each non-native state means, stated once for every screen.
    public static func explanation(for availability: Availability) -> String {
        switch availability {
        case .native:
            return "Implemented here, on the device."
        case .companion:
            return "Needs a helper process outside this app; the route that needs it says so."
        case .setupOnce:
            return "Needs one step on a computer; the phone does everything after that."
        case .restricted:
            return "iOS does not permit this for an app distributed this way."
        }
    }
}
