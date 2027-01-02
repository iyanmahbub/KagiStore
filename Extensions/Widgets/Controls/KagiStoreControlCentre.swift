//
//  KagiStoreControlCentre.swift
//  KagiStoreWidgets
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import SwiftUI
import WidgetKit

/// The five Control Center buttons, one per thing a person reaches for the app to
/// do. Each control opens KagiStore and hands it a job; none of them signs,
/// installs or downloads anything on its own, because a Control Center tap has no
/// way to confirm what it is about to act on.
///
/// Control widgets need iOS 18, so the whole surface is gated rather than shipped
/// as a control that silently does nothing on 17.

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreSearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.search") {
            ControlWidgetButton(action: OpenKagiStoreSearchIntent()) {
                Label("Search KagiStore", systemImage: "magnifyingglass")
            }
        }
        .displayName("Search KagiStore")
        .description("Open the storefront search from Control Center.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreImportIPAControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.import-ipa") {
            ControlWidgetButton(action: ImportIPAControlIntent()) {
                Label("Import IPA", systemImage: "square.and.arrow.down")
            }
        }
        .displayName("Import IPA")
        .description("Open the Library import picker.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreDownloadCopiedLinkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.download-copied-link") {
            ControlWidgetButton(action: DownloadCopiedLinkControlIntent()) {
                Label("Download Copied Link", systemImage: "link.badge.plus")
            }
        }
        .displayName("Download Copied Link")
        .description("Open KagiStore with the copied .ipa link ready to review.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreSignLatestIPAControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.sign-latest-ipa") {
            ControlWidgetButton(action: SignLatestIPAControlIntent()) {
                Label("Sign Latest IPA", systemImage: "signature")
            }
        }
        .displayName("Sign Latest IPA")
        .description("Open the library at the newest imported package.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreCertificateExpiryControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.certificate-expiry") {
            ControlWidgetButton(action: CertificateExpiryControlIntent()) {
                Label("Certificate Expiry", systemImage: "calendar.badge.clock")
            }
        }
        .displayName("Certificate Expiry")
        .description("Open the certificate list to check expiry dates.")
    }
}

// MARK: - Intents

/// Every control opens the app: the work itself needs a screen to confirm it.
struct OpenKagiStoreSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search KagiStore"
    static let description = IntentDescription("Open the storefront search.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct ImportIPAControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Import IPA"
    static let description = IntentDescription("Open the Library import picker.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct DownloadCopiedLinkControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Copied Link"
    static let description = IntentDescription("Open KagiStore to review a copied package link.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct SignLatestIPAControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Sign Latest IPA"
    static let description = IntentDescription("Open the library at the newest imported package.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct CertificateExpiryControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Certificate Expiry"
    static let description = IntentDescription("Open the certificates list to check expiry.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        .result()
    }
}
