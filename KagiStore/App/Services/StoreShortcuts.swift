// Copyright (c) KagiStore. All rights reserved.

import AppIntents
import Foundation

/// Catalogue of the intents KagiStore publishes to Shortcuts and Siri.
///
/// Keeping the list in one place lets the Automation settings screen and the
/// diagnostics export describe exactly which entry points exist without
/// duplicating the intent types.
public enum StoreShortcuts {
    /// One advertised automation entry point.
    public struct Descriptor: Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let summary: String
        public let symbol: String
        public let requiresAppOpen: Bool
    }

    /// Every intent the app registers with `AppShortcutsProvider`.
    public static var descriptors: [Descriptor] {
        [
            Descriptor(
                id: "refresh-all-apps",
                title: "Refresh All Apps",
                summary: "Re-sign eligible apps from local archives and re-check certificate health.",
                symbol: "arrow.clockwise",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "check-repository-updates",
                title: "Check Repository Updates",
                summary: "Refresh configured repositories and update the local catalog.",
                symbol: "arrow.clockwise",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "renew-expiring-profiles",
                title: "Renew Expiring Profiles",
                summary: "Re-sign eligible apps before their provisioning profiles expire.",
                symbol: "arrow.clockwise.circle",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "install-ipa",
                title: "Import IPA from URL",
                summary: "Queue an HTTPS IPA download into the library import folder.",
                symbol: "square.and.arrow.down",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "enable-jit",
                title: "Enable JIT",
                summary: "Request just-in-time debugging over an authorized pairing tunnel.",
                symbol: "bolt.fill",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "list-certificate-health",
                title: "List Certificate Health",
                summary: "Refresh and list expiry and OCSP revocation data for stored certificates.",
                symbol: "checkmark.seal",
                requiresAppOpen: true
            ),
            Descriptor(
                id: "import-pairing-file",
                title: "Import Pairing File",
                summary: "Validate and stage a Lockdown or Remote Pairing record.",
                symbol: "person.badge.key",
                requiresAppOpen: true
            )
        ]
    }

    /// Short titles used by Siri suggestions, matching `KagiAppIntents.appShortcuts`.
    public static var phraseCount: Int { descriptors.count }
}
