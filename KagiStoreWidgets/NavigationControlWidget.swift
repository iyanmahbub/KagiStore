// Copyright (c) KagiStore. All rights reserved.

import AppIntents
import Foundation
import KagiFoundation
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreSearchControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.search") {
            ControlWidgetButton(action: OpenKagiStoreSearchIntent()) {
                Label("Search KagiStore", systemImage: "magnifyingglass")
            }
        }
        .displayName("KagiStore Search")
        .description("Open the KagiStore Search tab from Control Center.")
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
        .description("Open KagiStore and review the copied IPA link before downloading.")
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
        .description("Open the signing sheet for the newest imported app archive.")
    }
}

@available(iOSApplicationExtension 18.0, *)
struct KagiStoreCertificateDaysControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kagistore.control.certificate-days") {
            ControlWidgetButton(action: OpenCertificateDaysControlIntent()) {
                Label {
                    Text(CertificateDaysControlLabel.value)
                } icon: {
                    Image(systemName: "checkmark.seal")
                }
            }
        }
        .displayName("Certificate Days Remaining")
        .description("Show active signing certificate days remaining and open Certificates.")
    }
}

@available(iOSApplicationExtension 18.0, *)
private enum ControlCenterNavigationRequest {
    static func store(_ destination: String) {
        let groupIdentifier = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let groupIdentifier,
              !groupIdentifier.isEmpty,
              !groupIdentifier.contains("$("),
              let defaults = UserDefaults(suiteName: groupIdentifier) else { return }
        defaults.set(destination, forKey: "pendingControlCenterDestination")
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct OpenKagiStoreSearchIntent: AppIntent {
    static let title: LocalizedStringResource = "Search KagiStore"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        ControlCenterNavigationRequest.store("search")
        return .result()
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct ImportIPAControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Import IPA"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        ControlCenterNavigationRequest.store("importIPA")
        return .result()
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct DownloadCopiedLinkControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Download Copied Link"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        ControlCenterNavigationRequest.store("downloadCopiedLink")
        return .result()
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct SignLatestIPAControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Sign Latest IPA"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        ControlCenterNavigationRequest.store("signLatestIPA")
        return .result()
    }
}

@available(iOSApplicationExtension 18.0, *)
private struct OpenCertificateDaysControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Certificate Days Remaining"
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        ControlCenterNavigationRequest.store("certificateDaysRemaining")
        return .result()
    }
}

private enum CertificateDaysControlLabel {
    static var value: String {
        let groupIdentifier = (Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let groupIdentifier,
              !groupIdentifier.isEmpty,
              !groupIdentifier.contains("$("),
              let defaults = UserDefaults(suiteName: groupIdentifier),
              let data = defaults.data(forKey: CertificateHealthSummary.storageKey),
              let summary = try? JSONDecoder().decode(CertificateHealthSummary.self, from: data),
              let days = summary.daysRemaining() else {
            return "Certificate days"
        }
        return "\(days) days"
    }
}
