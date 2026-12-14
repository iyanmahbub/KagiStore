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
                    Text(activeAccount?.appleIDEmail ?? "Your KagiStore account")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .layoutPriority(1)
                    Text(activeAccount == nil ? "No Apple ID connected" : "Apple ID signing is ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
            Text("One-Tap Setup Presets")
                .font(.subheadline.weight(.semibold))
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
                    SettingsStatusPill(title: "\(daysRemaining) days", tint: .green)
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
            SettingsStatusPill(title: "Active Certificate", tint: .green)
                .contextMenu {
                    Button("Copy Certificate Name", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = activeCertificate.name
                    }
                    Button("Test Certificate Health", systemImage: "checkmark.shield") {
                        toastMessage = activeCertificate.revocationStatus.isUsableForSigning
                            ? "Certificate health is active."
                            : "Certificate needs review."
                    }
                    Button("Reset Selection", systemImage: "arrow.counterclockwise") {
                        UserDefaults.standard.removeObject(forKey: "defaultP12Label")
                        toastMessage = "Default certificate selection cleared."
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
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            toastMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            withAnimation(.easeOut(duration: 0.2)) { toastMessage = nil }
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
