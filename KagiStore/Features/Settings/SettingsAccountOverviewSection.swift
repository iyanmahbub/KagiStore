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
            guard let archiveURL = app.archiveURL,
                  let size = try? archiveURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                return total
            }
            return total + Int64(size)
        }
    }

    var body: some View {
        Section {
            accountHero
            if let activeAccount { accountUsageSummary(activeAccount) }
            setupPresets
            if let activeCertificate {
                activeCertificateCard(activeCertificate)
            }
            statusSummary
        }
        .task { await refreshTransferHost() }
    }

    private func accountUsageSummary(_ account: StoredAppleIDAccount) -> some View {
        let weeklyLimit = max(0, account.maxWeeklyAppIDs)
        let remaining = max(0, weeklyLimit - account.registeredAppIDCount)
        let activeSlots = libraryApps.filter {
            $0.signedViaAppleID && ($0.expirationDate ?? .distantPast) > .now
        }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(remaining)/\(weeklyLimit) App IDs left", systemImage: "square.stack.3d.up")
                Spacer(minLength: 4)
                Text("\(activeSlots)/3 active")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.semibold))
            ProgressView(value: Double(remaining), total: Double(max(weeklyLimit, 1)))
                .tint(remaining == 0 ? .orange : .green)
        }
        .padding(12)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                    Text(activeAccount == nil ? "No Apple ID connected" : "Apple ID signing is ready")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                NavigationLink {
                    CertificatesView(container: container)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .padding(8)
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
                    Label("Free Apple ID Setup", systemImage: "person.crop.circle")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.accent)
                Button(action: applyPaidCertificatePreset) {
                    Label("Paid Certificate Setup", systemImage: "checkmark.seal")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(10)
        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
    }

    private func activeCertificateCard(_ certificate: StoredCertificate) -> some View {
        let remaining = daysRemaining
        let fraction = remaining.map { min(1, max(0, Double($0) / 365)) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Active Certificate")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                SettingsStatusPill(title: "Active", tint: .green)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(certificate.name)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer()
                Text(remaining.map { "\($0) days" } ?? "No expiry")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.green)
            }
            if let fraction {
                ProgressView(value: fraction)
                    .tint(.green)
            }
            if let expirationDate = certificate.expirationDate {
                Text("Expires \(expirationDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .crystalSurface(cornerRadius: 15, tint: .green)
        .contextMenu {
            Button("Copy Certificate Name", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = certificate.name
            }
            Button("Test Certificate Health", systemImage: "checkmark.shield") {
                toastMessage = certificate.revocationStatus.isUsableForSigning
                    ? "Certificate health is active."
                    : "Certificate needs review."
            }
            Button("Reset Selection", systemImage: "arrow.counterclockwise") {
                UserDefaults.standard.removeObject(forKey: "defaultP12Label")
                toastMessage = "Default certificate selection cleared."
            }
        }
    }

    private var statusSummary: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                SettingsStatusPill(
                    title: activeCertificate == nil && activeAccount == nil ? "No identity" : "Active",
                    tint: activeCertificate == nil && activeAccount == nil ? .secondary : .green
                )
                if let daysRemaining {
                    SettingsStatusPill(title: "\(daysRemaining) days", tint: .green)
                }
                SettingsStatusPill(
                    title: ByteCountFormatter.string(fromByteCount: archiveBytes, countStyle: .file),
                    tint: .blue
                )
                SettingsStatusPill(title: transferHost ?? "LAN idle", tint: transferHost == nil ? .secondary : .teal)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(6)
        .crystalSurface(cornerRadius: 14, tint: AppTheme.accent)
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
        defaults.set("native", forKey: "preferredSigningEngine")
        defaults.set(true, forKey: "autoFallbackEnabled")
        defaults.set("default", forKey: "anisetteServerMode")
        defaults.set(true, forKey: "multiAppleIDEnabled")
        showToast("Free Apple ID setup selected")
    }

    private func applyPaidCertificatePreset() {
        let defaults = UserDefaults.standard
        defaults.set("standard", forKey: "preferredSigningEngine")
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
