// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Settings landing summary for account, setup, certificate health, and live status.
struct SettingsAccountOverviewSection: View {
    let container: AppContainer

    @Environment(\.appReduceMotionEnabled) private var appReduceMotionEnabled
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse)
    private var libraryApps: [StoredLibraryApp]
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @AppStorage("defaultSigningTeamID") private var defaultSigningTeamID = ""
    @State private var transferHost: String?
    @State private var toastMessage: String?
    @State private var isCheckingCertificateHealth = false

    private var activeAccount: StoredAppleIDAccount? {
        let teamID = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        return appleIDAccounts.first(where: {
            !teamID.isEmpty && $0.teamIdentifier.caseInsensitiveCompare(teamID) == .orderedSame
        }) ?? appleIDAccounts.first
    }

    private var activeCertificate: StoredCertificate? {
        let teamID = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let usableCertificates = certificates.filter { certificate in
            certificate.revocationStatus.isUsableForSigning
                && (certificate.expirationDate ?? .distantFuture) > .now
        }
        return usableCertificates.first(where: {
            !teamID.isEmpty && $0.teamIdentifier?.caseInsensitiveCompare(teamID) == .orderedSame
        }) ?? usableCertificates.first
    }

    private var daysRemaining: Int? {
        guard let expirationDate = activeCertificate?.expirationDate else { return nil }
        return max(0, Calendar.current.dateComponents([.day], from: .now, to: expirationDate).day ?? 0)
    }

    private var activeTeamDescription: String {
        if let activeAccount {
            return "\(activeAccount.teamName) · \(activeAccount.teamIdentifier)"
        }
        if let activeCertificate {
            let name = activeCertificate.teamName ?? "Signing team"
            let identifier = activeCertificate.teamIdentifier ?? "Team ID unavailable"
            return "\(name) · \(identifier)"
        }
        let preferred = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        return preferred.isEmpty ? "No signing team selected" : "Preferred team · \(preferred)"
    }

    private var issueMessage: (title: String, detail: String)? {
        let preferredTeam = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingAccount = appleIDAccounts.first {
            !preferredTeam.isEmpty && $0.teamIdentifier.caseInsensitiveCompare(preferredTeam) == .orderedSame
        }
        let matchingCertificate = certificates.first {
            !preferredTeam.isEmpty && ($0.teamIdentifier ?? "").caseInsensitiveCompare(preferredTeam) == .orderedSame
        }
        if !preferredTeam.isEmpty && matchingAccount == nil && matchingCertificate == nil {
            return ("Preferred team is not available", "Choose a saved identity or update the team identifier in Signing Settings.")
        }
        if let certificate = matchingCertificate ?? certificates.first(where: { if case .revoked = $0.revocationStatus { true } else { false } }),
           case .revoked = certificate.revocationStatus {
            return ("Certificate revoked", "Review the affected identity before signing or automatically renewing apps.")
        }
        if let certificate = matchingCertificate ?? certificates.first(where: { ($0.expirationDate ?? .distantFuture) <= .now }),
           let expiration = certificate.expirationDate, expiration <= .now {
            return ("Certificate expired", "Select a current certificate or refresh the Apple ID signing session.")
        }
        if let account = matchingAccount ?? activeAccount, account.expirationDate <= .now {
            return ("Apple ID session expired", "Refresh the saved account in Certificates before using Apple ID signing.")
        }
        if let account = activeAccount,
           account.expirationDate.timeIntervalSinceNow <= 7 * 86_400 {
            return ("Apple ID session expires soon", "Refresh the saved account before its signing session ends.")
        }
        if let certificate = activeCertificate {
            switch certificate.revocationStatus {
            case .unknown, .checkFailed:
                return ("Certificate health needs a check", "Refresh OCSP status for the selected signing identity.")
            case .valid, .revoked:
                break
            }
        }
        if let certificate = activeCertificate, let days = CertificateHealthSummary(
            certificateName: certificate.name,
            expirationDate: certificate.expirationDate,
            revocationStatus: certificate.revocationStatus
        ).daysRemaining(), days <= 7 {
            return ("Certificate expires soon", "Review renewal options for the selected signing team.")
        }
        if activeAccount == nil && activeCertificate == nil {
            return ("No signing identity configured", "Add an Apple ID or certificate to enable signing and renewal.")
        }
        return nil
    }

    private var archiveBytes: Int64 {
        libraryApps.reduce(Int64(0)) { total, app in
            guard let archiveURL = app.resolvedArchiveURL,
                  let size = try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                return total
            }
            return total + Int64(size)
        }
    }

    var body: some View {
        Section {
            accountHero
            setupPresets
            statusSummary
        }
        .task { await refreshTransferHost() }
    }

    private var accountHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: activeAccount == nil ? "person.crop.circle" : "person.crop.circle.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(activeAccount?.appleIDEmail ?? "Signing identities")
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    Text(activeAccount == nil ? "Signing identity overview" : "Apple ID signing account")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(activeTeamDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                NavigationLink {
                    CertificatesView(container: container)
                } label: {
                    Text("Manage")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .accessibilityLabel("Manage accounts and certificates")
            }
            HStack(spacing: 10) {
                Button(action: copyUDID) {
                    Label("Copy UDID", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.accent)
                Text(deviceUDID.isEmpty ? "UDID not set" : String(deviceUDID.prefix(8)) + "…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if let toastMessage {
                Text(toastMessage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let issueMessage {
                Button {
                    container.tabs.selectImportDestination(.certificates)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issueMessage.title).font(.subheadline.weight(.semibold))
                            Text(issueMessage.detail)
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Certificates to review signing identities.")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
        .contextMenu {
            Button("Copy UDID", systemImage: "doc.on.doc", action: copyUDID)
            Button("Reset Setup Presets", systemImage: "arrow.counterclockwise", action: resetSetupPresets)
        }
    }

    private var setupPresets: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Signing Configuration Presets")
                .font(.subheadline.weight(.semibold))
            Text("Updates signing defaults for \(activeTeamDescription). Select the actual identity in Certificates.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(action: applyFreeAppleIDPreset) {
                    Label("Free Apple ID", systemImage: "person.crop.circle")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.accent)
                Button(action: applyPaidCertificatePreset) {
                    Label("Paid Certificate", systemImage: "checkmark.seal")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
    }

    private var statusSummary: some View {
        let weeklyLimit = max(0, activeAccount?.maxWeeklyAppIDs ?? 0)
        let remaining = max(0, weeklyLimit - (activeAccount?.registeredAppIDCount ?? 0))
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                SettingsStatusPill(
                    title: activeAccount == nil ? "No App IDs" : "\(remaining)/\(weeklyLimit) App IDs left",
                    tint: activeAccount == nil ? .secondary : .cyan
                )
                certificateStatusPill
                if let daysRemaining {
                    SettingsStatusPill(title: "\(daysRemaining) days", tint: daysRemaining <= 7 ? .orange : .green)
                }
                SettingsStatusPill(
                    title: ByteCountFormatter.string(fromByteCount: archiveBytes, countStyle: .file),
                    tint: .blue
                )
                SettingsStatusPill(
                    title: transferHost ?? "LAN idle",
                    tint: transferHost == nil ? .secondary : .teal
                )
            }
            .padding(.trailing, 12)
        }
        .padding(6)
        .crystalSurface(cornerRadius: 14, tint: AppTheme.accent)
    }

    @ViewBuilder
    private var certificateStatusPill: some View {
        if let activeCertificate {
            let healthTint: Color = switch activeCertificate.revocationStatus {
            case .valid: .green
            case .unknown, .checkFailed: .orange
            case .revoked: .red
            }
            SettingsStatusPill(
                title: "Certificate · \(activeCertificate.revocationStatus.displayTitle)",
                tint: healthTint
            )
                .contextMenu {
                    Button("Copy Certificate Name", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = activeCertificate.name
                    }
                    Button("Refresh Certificate Health", systemImage: "checkmark.shield") {
                        Task { await refreshCertificateHealth() }
                    }
                    .disabled(isCheckingCertificateHealth)
                    Button("Reset Default Certificate", systemImage: "arrow.counterclockwise") {
                        UserDefaults.standard.removeObject(forKey: "defaultCertificateID")
                        UserDefaults.standard.removeObject(forKey: "defaultP12Label")
                        toastMessage = "Default certificate preference cleared."
                    }
                }
        } else {
            SettingsStatusPill(title: "No certificate", tint: .secondary)
        }
    }

    private func copyUDID() {
        guard !deviceUDID.isEmpty else {
            showToast("Add a device UDID first.")
            return
        }
        UIPasteboard.general.string = deviceUDID
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        showToast("UDID copied")
    }

    private func showToast(_ message: String) {
        if appReduceMotionEnabled || systemReduceMotion {
            toastMessage = message
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                toastMessage = message
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if appReduceMotionEnabled || systemReduceMotion {
                toastMessage = nil
            } else {
                withAnimation(.easeOut(duration: 0.2)) { toastMessage = nil }
            }
        }
    }

    private func applyFreeAppleIDPreset() {
        let defaults = UserDefaults.standard
        defaults.set("automatic", forKey: "preferredSigningEngine")
        defaults.set(true, forKey: "autoFallbackEnabled")
        defaults.set("default", forKey: "anisetteServerMode")
        defaults.set(true, forKey: "multiAppleIDEnabled")
        showToast("Free Apple ID setup selected")
    }

    private func applyPaidCertificatePreset() {
        let defaults = UserDefaults.standard
        defaults.set("automatic", forKey: "preferredSigningEngine")
        defaults.set(true, forKey: "autoFallbackEnabled")
        defaults.set("profileDefaults", forKey: "defaultEntitlementPreset")
        showToast("Paid certificate setup selected")
    }

    private func resetSetupPresets() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "preferredSigningEngine")
        defaults.removeObject(forKey: "autoFallbackEnabled")
        defaults.removeObject(forKey: "anisetteServerMode")
        defaults.removeObject(forKey: "defaultEntitlementPreset")
        defaults.removeObject(forKey: "multiAppleIDEnabled")
        showToast("Setup preferences reset")
    }

    @MainActor
    private func refreshCertificateHealth() async {
        guard !isCheckingCertificateHealth else { return }
        isCheckingCertificateHealth = true
        defer { isCheckingCertificateHealth = false }
        do {
            let count = try await container.checkCertificateHealth()
            showToast("Checked health for \(count) certificate(s).")
        } catch {
            showToast("Certificate health check failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private func refreshTransferHost() async {
        transferHost = await container.transferHubServer.currentAddress()?.url?.host
    }
}

private struct SettingsStatusPill: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .foregroundStyle(tint)
            .background(tint.opacity(0.13), in: Capsule())
    }
}
