//
//  CompatibilityPassportSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit
#if canImport(UIKit)
    import UIKit
#endif

/// Read-only presentation of the persisted compatibility passport. Refresh
/// recomputes from current package and actual host OS facts; no installation
/// or signing authorization is inferred by this view.
struct CompatibilityPassportSection: View {
    let report: IPAInspectionReport
    var packageURL: URL? = nil
    var publisher: String? = nil
    var signing: AppCompatibilityPassport.SigningEvidence = .init()
    @State private var passport: AppCompatibilityPassport?
    @State private var refreshError: String?
    @State private var refreshGeneration = 0

    private var deviceFacts: AppCompatibilityPassport.DeviceFacts {
        #if canImport(UIKit)
            AppCompatibilityPassport.DeviceFacts(osVersion: UIDevice.current.systemVersion)
        #else
            AppCompatibilityPassport.DeviceFacts()
        #endif
    }

    private var refreshKey: String {
        [report.packageSHA256, publisher ?? "", deviceFacts.osVersion ?? "",
         signing.identityReference ?? "", signing.profileUUID ?? "",
         signing.profileRevision ?? "", String(signing.profileCMSVerified), String(signing.codeCMSVerified),
         signing.eligibility.rawValue].joined(separator: "|")
    }

    var body: some View {
        Section("App Compatibility Passport") {
            if let passport {
                Label(statusTitle(passport.status), systemImage: statusIcon(passport.status))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusColor(passport.status))
                Text("Static package evidence is separate from device authentication and actual installation. Signing readiness is not inferred from a matching identity or profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Package", value: passport.packageIdentity)
                if let publisher = passport.publisher {
                    LabeledContent("Publisher (source attribution)", value: publisher)
                } else {
                    LabeledContent("Publisher (source attribution)", value: "Not available")
                }
                LabeledContent("Content SHA-256", value: passport.contentSHA256)
                    .textSelection(.enabled)
                LabeledContent("Platform", value: passport.platform)
                LabeledContent("Minimum OS", value: passport.minimumOSVersion ?? "Unknown")
                LabeledContent(
                    "Device families",
                    value: passport.supportedDeviceFamilies?.joined(separator: ", ") ?? "Unknown")
                LabeledContent(
                    "Architectures",
                    value: passport.architectures.isEmpty ? "Unknown" : passport.architectures.joined(separator: ", "))
                DisclosureGroup("Bundle components (\(passport.bundleComponents.count))") {
                    ForEach(passport.bundleComponents, id: \.self) { Text($0).font(.caption) }
                }
                DisclosureGroup("Declared capabilities (\(passport.declaredCapabilities.count))") {
                    ForEach(passport.declaredCapabilities, id: \.self) { Text($0).font(.caption) }
                    ForEach(passport.bundleEntitlementKeys.keys.sorted(), id: \.self) { path in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(path).font(.caption.weight(.medium))
                            Text(passport.bundleEntitlementKeys[path, default: []].joined(separator: ", "))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                DisclosureGroup("Declared URL schemes (\(passport.declaredURLs.count))") {
                    ForEach(passport.declaredURLs, id: \.self) { Text($0).font(.caption) }
                }
                DisclosureGroup("Privacy declarations (\(passport.privacyDeclarations.count))") {
                    ForEach(passport.privacyDeclarations, id: \.self) { Text($0).font(.caption) }
                    Text("Declarations only; these do not prove runtime access or user consent.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if !passport.backgroundModes.isEmpty {
                    LabeledContent("Background modes", value: passport.backgroundModes.joined(separator: ", "))
                }
                if let sharing = passport.fileSharingEnabled {
                    LabeledContent("File sharing declared", value: sharing ? "Yes" : "No")
                }
                LabeledContent("Embedded profile", value: passport.embeddedProfileUUID ?? "Not present")
                if let expiry = passport.embeddedProfileExpiry {
                    LabeledContent("Profile expiry", value: expiry.formatted(date: .abbreviated, time: .omitted))
                }
                LabeledContent("Signer certificate fingerprints", value: "\(passport.signingIdentitySHA256.count)")
                if !passport.integrityFindings.isEmpty {
                    DisclosureGroup("Integrity findings (\(passport.integrityFindings.count))") {
                        ForEach(Array(passport.integrityFindings.enumerated()), id: \.offset) { item in
                            Text(item.element).font(.caption)
                        }
                    }
                }
                Text(passport.installationEvidence)
                    .font(.caption2).foregroundStyle(.secondary)
                ForEach(passport.findings) { finding in
                    VStack(alignment: .leading, spacing: 3) {
                        Label(finding.message, systemImage: finding.status == .blocked ? "xmark.octagon" : "info.circle")
                            .font(.footnote.weight(.medium))
                        Text(finding.evidence)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let action = finding.action {
                            Text(action).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                LabeledContent("Refreshed", value: passport.generatedAt.formatted(date: .abbreviated, time: .shortened))
            } else {
                ProgressView("Preparing compatibility evidence…")
            }
            if let refreshError {
                Text(refreshError).font(.caption).foregroundStyle(Theme.warning)
            }
            Button {
                Task { await refresh(force: true) }
            } label: {
                Label("Refresh passport", systemImage: "arrow.clockwise")
            }
        }
        .task(id: refreshKey) { await refresh(force: false) }
    }

    @MainActor
    private func refresh(force: Bool) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let requestedKey = refreshKey
        passport = nil
        refreshError = nil
        do {
            let currentReport: IPAInspectionReport
            if let packageURL {
                currentReport = try await Task.detached(priority: .utility) {
                    try IPAInspectionService().inspect(packageURL)
                }.value
            } else {
                currentReport = report
            }
            let service = AppCompatibilityPassportService()
            let facts = deviceFacts
            let currentSigning = signing
            let sourcePublisher = publisher
            if !force {
                let cached = await Task.detached(priority: .utility) {
                    service.cached(
                        for: currentReport, device: facts,
                        signing: currentSigning, publisher: sourcePublisher)
                }.value
                guard generation == refreshGeneration, requestedKey == refreshKey else { return }
                if let cached {
                    passport = cached
                    return
                }
            }
            let refreshed = try await Task.detached(priority: .utility) {
                try service.refresh(
                    from: currentReport, device: facts,
                    signing: currentSigning, publisher: sourcePublisher)
            }.value
            guard generation == refreshGeneration, requestedKey == refreshKey else { return }
            passport = refreshed
            refreshError = nil
        } catch {
            guard generation == refreshGeneration, requestedKey == refreshKey else { return }
            refreshError = "Could not refresh passport: \(error.localizedDescription)"
        }
    }

    private func statusTitle(_ status: AppCompatibilityPassport.Status) -> String {
        switch status {
        case .verifiedCompatible: "Verified compatible for known checks"
        case .blocked: "Blocked by a finding"
        case .potential: "Potential; not fully verified"
        case .unknown: "Unknown with available device evidence"
        case .notChecked: "Not checked"
        }
    }

    private func statusIcon(_ status: AppCompatibilityPassport.Status) -> String {
        switch status {
        case .verifiedCompatible: "checkmark.shield.fill"
        case .blocked: "xmark.shield.fill"
        case .potential: "questionmark.circle"
        case .unknown: "questionmark.diamond"
        case .notChecked: "minus.circle"
        }
    }

    private func statusColor(_ status: AppCompatibilityPassport.Status) -> Color {
        switch status {
        case .verifiedCompatible: Theme.success
        case .blocked: Theme.warning
        case .potential, .unknown, .notChecked: .secondary
        }
    }
}
