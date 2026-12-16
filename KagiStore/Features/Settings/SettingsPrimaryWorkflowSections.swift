// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

struct SettingsWorkflowHeader: View {
    let account: StoredAppleIDAccount?
    let certificate: StoredCertificate?
    let configuredAnisetteHost: String?
    let searchText: Binding<String>
    let searchFocused: FocusState<Bool>.Binding
    let recentChips: [String]
    let results: [SettingsSearchEntry]
    @Binding var highlightedSection: String?
    let onOpenSearchResult: (SettingsSearchEntry) -> Void
    let onSelectRecentChip: (String) -> Void
    let onCommitSearch: (String) -> Void
    let onOpenSigner: () -> Void
    let onOpenGames: () -> Void
    let cooldown: TimeInterval
    let onSwitchServer: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("defaultSigningTeamID") private var selectedTeam = ""
    @AppStorage("privacyBlurWhenInactive") private var privacyMask = false
    @AppStorage("settings.workflowPreset") private var workflowPreset = "balanced"

    private var hidden: Bool { privacyMask }
    private var maskedHost: String {
        guard !hidden else { return "Hidden by Privacy Mask" }
        return configuredAnisetteHost ?? "System default"
    }
    private var quota: (Int, Int) {
        let limit = max(0, account?.maxWeeklyAppIDs ?? 10)
        return (max(0, limit - (account?.registeredAppIDCount ?? 0)), limit)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                accountSummary
                searchField
                recentSearches
                searchResultsContent
                statusNotice
                SettingsWorkflowCapsulePicker(
                    title: "Quick preference preset",
                    options: [
                        SettingsWorkflowChoice(title: "Balanced", value: "balanced"),
                        SettingsWorkflowChoice(title: "Quota Saver", value: "quotaSaver"),
                        SettingsWorkflowChoice(title: "Power", value: "power")
                    ],
                    selection: $workflowPreset
                )
                .onChange(of: workflowPreset) { _, value in applyPreset(value) }
            }
            .padding(10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.header"))
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 8, trailing: 14))
        .id("settings.header")
    }

    private var accountSummary: some View {
        HStack(spacing: 12) {
            SettingsWorkflowBadge(symbol: "person.crop.circle.badge.checkmark", tint: .blue)
            VStack(alignment: .leading, spacing: 3) {
                Text(hidden ? "Account hidden" : (account?.appleIDEmail ?? "No saved Apple ID"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(hidden ? "Team hidden" : (account.map { "\($0.teamName) · \($0.teamIdentifier)" } ?? (selectedTeam.isEmpty ? "No active developer team" : selectedTeam)))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text("\(quota.0)/\(quota.1) App IDs · \(maskedHost)")
                    .font(.caption2.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let certificate {
                Image(systemName: certificate.revocationStatus == .valid ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .foregroundStyle(certificate.revocationStatus == .valid ? Color.green : Color.orange)
                    .accessibilityLabel("Certificate \(certificate.revocationStatus.displayTitle)")
            }
        }
        .padding(13)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.13), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Active account and team. \(hidden ? "Details hidden by Privacy Mask." : "\(quota.0) of \(quota.1) App IDs remaining.")")
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search Settings", text: searchText)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                .focused(searchFocused)
                .onSubmit { onCommitSearch(searchText.wrappedValue) }
                .accessibilityIdentifier("settings.searchField")
            if !searchText.wrappedValue.isEmpty {
                Button { searchText.wrappedValue = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear Settings search")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.13), lineWidth: 1))
    }

    @ViewBuilder
    private var recentSearches: some View {
        if !recentChips.isEmpty && searchText.wrappedValue.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(recentChips, id: \.self) { chip in
                        Button(chip) { onSelectRecentChip(chip) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("settings.recentSearch.\(chip)")
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder
    private var searchResultsContent: some View {
        if !searchText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if results.isEmpty {
                VStack(spacing: 10) {
                    ContentUnavailableView.search(text: searchText.wrappedValue)
                    HStack(spacing: 10) {
                        Button("Open Signer", action: onOpenSigner).buttonStyle(.bordered)
                        Button("Open Games", action: onOpenGames).buttonStyle(.bordered)
                    }
                }
                .frame(minHeight: 70)
            } else {
                VStack(spacing: 0) {
                    ForEach(results.prefix(6)) { entry in
                        Button { onOpenSearchResult(entry) } label: {
                            SettingsSearchResultRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        if entry.id != results.prefix(6).last?.id { SettingsRowSeparator() }
                    }
                }
                .padding(8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private var statusNotice: some View {
        if cooldown > 0 {
            HStack(spacing: 10) {
                Label("Apple service is cooling down · \(Int(cooldown / 60)) min", systemImage: "clock.badge.exclamationmark")
                    .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                Spacer(minLength: 4)
                Button("Switch Server", action: onSwitchServer).font(.caption.weight(.semibold))
            }
            .padding(11)
            .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.55), lineWidth: 1))
            .accessibilityElement(children: .contain)
        } else if let certificate, case .revoked = certificate.revocationStatus {
            Label("The selected signing certificate is revoked. Review certificate policy.", systemImage: "exclamationmark.shield.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                .padding(11).background(Color.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.55), lineWidth: 1))
        }
    }

    private func applyPreset(_ value: String) {
        let defaults = UserDefaults.standard
        switch value {
        case "quotaSaver":
            defaults.set(true, forKey: "wifiOnlyDownloads")
            defaults.set(1, forKey: "downloads.maxConcurrent")
            defaults.set(false, forKey: "automaticAppUpdatesEnabled")
        case "power":
            defaults.set(false, forKey: "wifiOnlyDownloads")
            defaults.set(4, forKey: "downloads.maxConcurrent")
            defaults.set(true, forKey: "autoRefreshEnabled")
        default:
            defaults.set(2, forKey: "downloads.maxConcurrent")
            defaults.set(true, forKey: "autoRefreshEnabled")
        }
    }
}

struct SettingsAppleAccountWorkflowSection: View {
    let container: AppContainer
    let account: StoredAppleIDAccount?
    @Binding var highlightedSection: String?
    @AppStorage("privacyBlurWhenInactive") private var privacyMask = false
    @AppStorage("developerDeviceName") private var developerDeviceName = "iPhone"

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.account") {
                SettingsWorkflowRow("Saved Apple IDs", detail: account.map { privacyMask ? "Hidden by Privacy Mask" : "\($0.teamName) · \($0.teamIdentifier)" } ?? "Manage saved accounts and team identities", symbol: "person.2.fill", tint: .blue) {
                    CertificatesView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowRow("Anisette v3 Server", detail: "\(maskedHost) · Check protocol, client info, and device ID", symbol: "server.rack", tint: .indigo) {
                    SettingsAdvancedSettingsView(page: .appleAccount, container: container)
                }
                SettingsRowSeparator()
                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom certificate machine name").font(.subheadline.weight(.semibold))
                    TextField("Device name", text: $developerDeviceName)
                        .textInputAutocapitalization(.words).autocorrectionDisabled().textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.account"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("APPLE ACCOUNT") }
        .id("settings.account")
    }

    private var maskedHost: String {
        UserDefaults.standard.bool(forKey: "privacyBlurWhenInactive")
            ? "Hidden by Privacy Mask"
            : (account?.anisetteServerURL.host ?? container.configuration.anisetteServerURL?.host ?? "System default")
    }
}

struct SettingsTrustWorkflowSection: View {
    let container: AppContainer
    let certificate: StoredCertificate?
    @Binding var highlightedSection: String?
    @AppStorage("certificateRevocationGuardrail") private var revocationPolicy = "warn"
    @AppStorage("ocspCheckFrequencyHours") private var ocspFrequencyHours = 24
    @AppStorage("selfHealRevokedApps") private var selfHealRevokedApps = true
    @AppStorage("keepAppsSigned") private var keepAppsSigned = true
    @State private var checking = false
    @State private var message: String?

    private var frequencyBinding: Binding<String> {
        Binding(get: { String(ocspFrequencyHours) }, set: { ocspFrequencyHours = Int($0) ?? 24 })
    }

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.trust") {
                SettingsWorkflowRow("Certificates & App IDs", detail: certificate?.name ?? "Review certificates, teams, and App ID usage", symbol: "checkmark.seal.fill", tint: .green) {
                    CertificatesView(container: container)
                }
                SettingsRowSeparator()
                SettingsWorkflowCapsulePicker(title: "Revoked Cert", options: [
                    SettingsWorkflowChoice(title: "Warn", value: "warn"),
                    SettingsWorkflowChoice(title: "Block", value: "block"),
                    SettingsWorkflowChoice(title: "Allow", value: "allow")
                ], selection: $revocationPolicy)
                SettingsRowSeparator()
                SettingsWorkflowCapsulePicker(title: "OCSP Check Frequency", options: [
                    SettingsWorkflowChoice(title: "Refresh", value: "0"),
                    SettingsWorkflowChoice(title: "Hourly", value: "1"),
                    SettingsWorkflowChoice(title: "6 hours", value: "6"),
                    SettingsWorkflowChoice(title: "Daily", value: "24")
                ], selection: frequencyBinding)
                SettingsRowSeparator()
                SettingsWorkflowButtonRow(title: checking ? "Checking Certificates…" : "Check Now", detail: message ?? "Refresh OCSP status for saved certificates", symbol: "arrow.clockwise.circle", tint: .teal, isDisabled: checking) {
                    Task { await checkCertificates() }
                }
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Self-Heal Revoked Apps", detail: "Re-sign eligible apps after revocation", symbol: "cross.case.fill", tint: .orange, isOn: $selfHealRevokedApps)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "Keep Apps Signed", detail: "Schedule renewal before profile expiry", symbol: "arrow.clockwise", tint: .green, isOn: $keepAppsSigned)
                SettingsRowSeparator()
                SettingsWorkflowRow("Advanced Trust", detail: "Launch checks, certificate isolation, export format", symbol: "lock.shield.fill", tint: .purple) {
                    SettingsAdvancedSettingsView(page: .trust, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.trust"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("CERTIFICATES & TRUST") }
        .id("settings.trust")
        .alert("Certificate Check", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    @MainActor private func checkCertificates() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do { message = "Checked health for \(try await container.checkCertificateHealth()) certificate(s)." } catch { message = error.localizedDescription }
    }
}

struct SettingsSigningBundleWorkflowSection: View {
    let container: AppContainer
    @Binding var highlightedSection: String?
    @AppStorage("preferredSigningEngine") private var engine = "automatic"
    @AppStorage("preferredTransportEngine") private var installMethod = "automatic"
    @AppStorage("extensionSigningPolicy") private var extensionMode = "keepMatch"
    @AppStorage("ppqProtectionEnabled") private var ppqProtection = false

    private var extensionBinding: Binding<String> {
        Binding(get: {
            switch extensionMode {
            case "mainProfile": "main"
            case "removeUncovered": "strip"
            default: "keep"
            }
        }, set: {
            switch $0 {
            case "main": extensionMode = "mainProfile"
            case "strip": extensionMode = "removeUncovered"
            default: extensionMode = "keepMatch"
            }
        })
    }

    var body: some View {
        Section {
            SettingsWorkflowCard(isHighlighted: highlightedSection == "settings.signing") {
                SettingsWorkflowCapsulePicker(title: "Signing Engine", options: [
                    SettingsWorkflowChoice(title: "Auto", value: "automatic"),
                    SettingsWorkflowChoice(title: "Core", value: "core"),
                    SettingsWorkflowChoice(title: "Native", value: "native"),
                    SettingsWorkflowChoice(title: "Standard", value: "standard")
                ], selection: $engine)
                SettingsRowSeparator()
                SettingsWorkflowCapsulePicker(title: "Installation Route", options: [
                    SettingsWorkflowChoice(title: "Automatic", value: "automatic"),
                    SettingsWorkflowChoice(title: "Local", value: "localServer"),
                    SettingsWorkflowChoice(title: "Remote", value: "externalManifest"),
                    SettingsWorkflowChoice(title: "Pairing", value: "pairingTunnel"),
                    SettingsWorkflowChoice(title: "Container", value: "virtualContainer")
                ], selection: $installMethod)
                SettingsRowSeparator()
                SettingsWorkflowCapsulePicker(title: "Extensions", options: [
                    SettingsWorkflowChoice(title: "Keep", value: "keep"),
                    SettingsWorkflowChoice(title: "Main", value: "main"),
                    SettingsWorkflowChoice(title: "Strip", value: "strip")
                ], selection: extensionBinding)
                SettingsRowSeparator()
                SettingsWorkflowToggleRow(title: "PPQ Protection", detail: "Use the saved default for new signing sheets", symbol: "shield.lefthalf.filled", tint: .purple, isOn: $ppqProtection)
                SettingsRowSeparator()
                SettingsWorkflowRow("Advanced Bundle Rules", detail: "Bundle IDs, batch signing, injection, clone naming", symbol: "slider.horizontal.3", tint: .blue) {
                    SettingsAdvancedSettingsView(page: .bundle, container: container)
                }
            }
            .modifier(SettingsJumpPulse(isActive: highlightedSection == "settings.signing"))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 8, trailing: 14))
        } header: { Text("SIGNING & BUNDLE") }
        .id("settings.signing")
    }
}
