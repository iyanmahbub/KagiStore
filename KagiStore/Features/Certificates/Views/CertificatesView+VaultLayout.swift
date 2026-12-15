// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UserNotifications
import Foundation

extension CertificatesView {
    var vaultBackgroundColor: Color {
        (AppTheme.SurfaceTheme(rawValue: structuralSurfaceThemeRawValue) ?? .crystalLiquidGlass).canvasTint
    }
    var vaultBackground: some View {
        ZStack {
            vaultBackgroundColor
            RadialGradient(
                colors: [AppTheme.accent.opacity(0.10), .clear],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 440
            )
            LinearGradient(
                colors: [.white.opacity(0.015), .clear, .black.opacity(0.08)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    var vaultTitle: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Certificates").font(.system(size: 30, weight: .bold, design: .rounded)).tracking(-0.6)
                Text("\(AppConfiguration().displayName) Vault").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Image(systemName: appLockEnabled ? "faceid" : "lock.shield.fill").font(.caption.weight(.bold))
                Text(appLockEnabled ? "Vault Protected · Face ID" : "Keychain Protected")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.green.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.green.opacity(0.18), lineWidth: 1))
        }
        .padding(.bottom, 2)
    }

    var emptyVaultCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "wallet.bifold.fill").font(.system(size: 34)).foregroundStyle(.cyan)
            Text("Your signing vault is ready").font(.title3.bold())
            Text(
                "Import a certificate or connect an Apple ID. Your identities appear together "
                    + "in one private Wallet deck."
            )
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultGlassSurface(cornerRadius: 26)
    }

    var vaultCertificateDisplayItems: [VaultCertificateDisplayItem] {
        let selectedIdentityID = activeIdentity?.id
        let activeSigningCertificateID: UUID?
        if let configuredID = UUID(uuidString: activeCertificateIdentityID) {
            activeSigningCertificateID = configuredID
        } else {
            activeSigningCertificateID = activeIdentity?.certificate?.id
        }
        let certificateItems = certificates.map { certificate -> VaultCertificateDisplayItem in
            let identityID = "certificate:\(certificate.id.uuidString)"
            let isSelected = selectedIdentityID == identityID
            let isActiveSigning = activeSigningCertificateID == certificate.id
            let statusWord = certificateStatusWord(certificate)
            let nickname = identityProfiles[certificate.id]?.nickname ?? ""
            var tags = [
                String(localized: "Certificate"),
                distributionTag(certificate.distributionKindRaw)
            ]
            if certificate.entitlementsXML?.contains(".*") == true {
                tags.append(String(localized: "Wildcard"))
            }
            if isActiveSigning {
                tags.append(String(localized: "KagiStore active signing"))
            }
            return VaultCertificateDisplayItem(
                id: identityID,
                kind: .certificate,
                title: nickname.isEmpty ? certificate.name : nickname,
                certificateName: certificate.name,
                isSelected: isSelected,
                isActiveSigningCertificate: isActiveSigning,
                statusWord: statusWord,
                daysRemaining: daysRemaining(until: certificate.expirationDate),
                expiryDate: certificate.expirationDate,
                team: certificate.teamName ?? certificate.teamIdentifier ?? String(localized: "Unavailable"),
                issuer: certificateIssuerNames[certificate.id] ?? String(localized: "Issuer unavailable"),
                devices: certificate.provisionsAllDevices
                    ? String(localized: "All devices")
                    : certificate.provisionedDevices.isEmpty
                        ? String(localized: "No devices")
                        : String(localized: "\(certificate.provisionedDevices.count) devices"),
                ocsp: statusWord,
                entitlements: certificate.entitlementKeys.isEmpty
                    ? String(localized: "No entitlements")
                    : certificate.entitlementKeys.joined(separator: ", "),
                tags: tags,
                canRevokeCertificate: false
            )
        }
        let accountItems = appleIDAccounts.map { account -> VaultCertificateDisplayItem in
            let identityID = "apple-id:\(account.id.uuidString)"
            let associatedCertificate = certificates.first {
                $0.serialNumberHex == account.certificateSerialNumber
                    && !account.certificateSerialNumber.isEmpty
            }
            let statusWord = associatedCertificate.map(certificateStatusWord)
                ?? (account.expirationDate > .now && !account.certificateSerialNumber.isEmpty
                    ? String(localized: "Valid") : String(localized: "Warning"))
            return VaultCertificateDisplayItem(
                id: identityID,
                kind: .appleID,
                title: account.teamName,
                certificateName: account.appleIDEmail,
                isSelected: selectedIdentityID == identityID,
                isActiveSigningCertificate: false,
                statusWord: statusWord,
                daysRemaining: daysRemaining(until: account.expirationDate),
                expiryDate: account.expirationDate,
                team: "\(account.teamName) · \(account.teamIdentifier)",
                issuer: associatedCertificate.flatMap { certificateIssuerNames[$0.id] }
                    ?? String(localized: "Apple ID Developer Team"),
                devices: String(localized: "Not applicable"),
                ocsp: associatedCertificate.map(certificateStatusWord)
                    ?? String(localized: "Unavailable"),
                entitlements: associatedCertificate?.entitlementKeys.isEmpty == false
                    ? associatedCertificate?.entitlementKeys.joined(separator: ", ") ?? ""
                    : String(localized: "Apple ID Developer Team"),
                tags: [String(localized: "Apple ID"), String(localized: "Apple ID team")],
                canRevokeCertificate: !account.certificateSerialNumber.isEmpty
            )
        }
        return (certificateItems + accountItems).sorted { lhs, rhs in
            if lhs.isActiveSigningCertificate != rhs.isActiveSigningCertificate {
                return !lhs.isActiveSigningCertificate
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private func certificateStatusWord(_ certificate: StoredCertificate) -> String {
        switch certificate.revocationStatus {
        case .revoked:
            String(localized: "Revoked")
        case .valid:
            certificate.expirationDate.map { $0 <= .now } == true
                ? String(localized: "Warning") : String(localized: "Valid")
        case .unknown, .checkFailed:
            String(localized: "Warning")
        }
    }

    private func distributionTag(_ rawValue: String) -> String {
        switch rawValue {
        case "development": String(localized: "Development")
        case "adHoc": String(localized: "Ad Hoc")
        case "appStore": String(localized: "App Store")
        case "enterprise": String(localized: "Enterprise")
        default: String(localized: "Certificate profile")
        }
    }

    private func daysRemaining(until date: Date?) -> Int {
        guard let date else { return 0 }
        return max(0, Int(ceil(date.timeIntervalSinceNow / 86_400)))
    }

    var vaultCertificateShowcase: some View {
        VaultCertificateShowcaseSection(
            items: vaultCertificateDisplayItems,
            onImportPKCS12: {
                startsWithZIPImport = false
                showingImportSheet = true
            },
            onAddAppleID: { showingAppleIDSheet = true },
            onSelectItem: { item in
                if let identity = walletIdentities.first(where: { $0.id == item.id }) {
                    setActive(identity)
                }
            },
            onManageAccount: { item in
                if let identity = walletIdentities.first(where: { $0.id == item.id }) {
                    manageIdentity(identity)
                }
            },
            onRefreshItem: { item in
                if let identity = walletIdentities.first(where: { $0.id == item.id }) {
                    refreshIdentity(identity)
                }
            },
            onDeleteItem: { item in
                if let identity = walletIdentities.first(where: { $0.id == item.id }) {
                    removeIdentity(identity)
                }
            },
            onRevokeCertificate: { item in
                guard let identity = walletIdentities.first(where: { $0.id == item.id }),
                      let account = identity.account else { return }
                accountPendingRevocation = account
            }
        )
    }

    var identityEntryCards: some View {
        HStack(spacing: 10) {
            CertificateActionCard(
                title: "Import Identity",
                subtitle: "P12, profile or ZIP bundle",
                symbol: "square.and.arrow.down",
                tint: .cyan
            ) {
                startsWithZIPImport = false
                showingImportSheet = true
            }
            CertificateActionCard(
                title: "Sign in with Apple ID",
                subtitle: "Create a signing identity",
                symbol: "person.badge.key",
                tint: AppTheme.accent
            ) {
                showingAppleIDSheet = true
            }
        }
        .frame(maxWidth: .infinity)
    }

    var walletDeck: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SIGNING IDENTITIES").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                Spacer()
                Text("\(walletIdentities.count) in vault").font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(walletIdentities) { identity in
                            Group {
                                if let active = activeIdentity, identity.id == active.id {
                                    WalletIdentityCard(
                                        identity: active,
                                        isActive: true,
                                        signedApps: signedApps(for: active),
                                        onTap: { openDetails(for: active) },
                                        onExpand: { openDetails(for: active) }
                                    )
                                    .matchedGeometryEffect(
                                        id: "vault-hero-\(active.id)",
                                        in: identityNamespace
                                    )
                                } else {
                                    WalletIdentityCard(
                                        identity: identity,
                                        isActive: false,
                                        signedApps: signedApps(for: identity),
                                        onTap: { setActive(identity) },
                                        onExpand: {
                                            setActive(identity)
                                            openDetails(for: identity)
                                        }
                                    )
                                }
                            }
                            .containerRelativeFrame(.horizontal, count: 1, spacing: 12)
                            .clipped()
                            .id(identity.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 12)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $walletCarouselTargetID, anchor: .center)
                .onChange(of: walletCarouselTargetID) { _, targetID in
                    guard let targetID,
                          let identity = walletIdentities.first(where: { $0.id == targetID }),
                          identity.id != activeIdentity?.id else { return }
                    setActive(identity)
                }
                .onChange(of: activeIdentity?.id) { _, targetID in
                    guard let targetID, walletCarouselTargetID != targetID else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(targetID, anchor: .center)
                    }
                }
                .onAppear {
                    walletCarouselTargetID = activeIdentity?.id
                }
            }
            .frame(height: 273)
            if walletIdentities.count > 1 {
                HStack(spacing: 5) {
                    ForEach(walletIdentities) { identity in
                        Capsule().fill(identity.id == activeIdentity?.id ? Color.cyan : Color.white.opacity(0.16))
                            .frame(width: identity.id == activeIdentity?.id ? 20 : 6, height: 5)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel("\(walletIdentities.count) identities. Active: \(activeIdentity?.title ?? "none")")
            }
        }
    }

    var appIDQuotaTracker: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("FREE APP ID QUOTA").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                Spacer()
                if appleIDAccounts.count > 1 {
                    Button {
                        Task { await refreshAllAppleIDUsage() }
                    } label: {
                        if refreshingAllAppleIDAccounts {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh All Teams", systemImage: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .disabled(refreshingAppleIDAccountID != nil || refreshingAllAppleIDAccounts)
                }
            }
            ForEach(appleIDAccounts) { account in
                let records = (try? JSONDecoder().decode([AppleIDAppIDRecord].self, from: account.appIDInventoryData ?? Data())) ?? []
                let items = AppleIDAppIDInventory.map(records, to: installedAppIDBundles)
                let weeklySlotsRemaining = AppleIDAppIDUsageLedger.status(
                    teamIdentifier: account.teamIdentifier
                ).remaining
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.appleIDEmail).font(.caption.weight(.semibold))
                            Text("\(weeklySlotsRemaining) of \(AppleIDAppIDUsageLedger.weeklyLimit) weekly slots remaining")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await refreshAppleIDUsage(account) }
                        } label: {
                            if refreshingAppleIDAccountID == account.id {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(refreshingAppleIDAccountID != nil || refreshingAllAppleIDAccounts)
                        .accessibilityLabel("Refresh App ID inventory")
                    }
                    ProgressView(
                        value: Double(weeklySlotsRemaining),
                        total: Double(AppleIDAppIDUsageLedger.weeklyLimit)
                    )
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.isUnused ? "circle.dashed" : "app.badge.checkmark")
                                .foregroundStyle(item.isUnused ? .orange : .cyan)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.owner?.displayName ?? "Not on this iPhone")
                                    .font(.caption.weight(.medium))
                                Text(item.record.identifier).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                if let expiry = item.record.expirationDate {
                                    Text("Expires \(expiry.formatted(date: .abbreviated, time: .omitted)) · frees in \(item.daysUntilExpiry() ?? 0) days")
                                        .font(.caption2).foregroundStyle(.secondary)
                                } else {
                                    Text("Expiry date unavailable").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    if items.isEmpty {
                        Text("Refresh to load active App IDs and expiry dates.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .vaultGlassSurface(cornerRadius: 18)
            }
        }
    }

    var deviceTools: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DEVICE & TUNNEL").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "iphone.gen3").foregroundStyle(.cyan).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Device UDID").font(.caption.weight(.semibold))
                        Text(deviceUDID.isEmpty ? "Not set" : deviceUDID)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        UIPasteboard.general.string = deviceUDID
                        copiedUDID = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.6))
                            copiedUDID = false
                        }
                    } label: {
                        Label(
                            copiedUDID ? "Copied" : "Copy",
                            systemImage: copiedUDID ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .disabled(deviceUDID.isEmpty)
                    .buttonStyle(.bordered)
                }
                Divider().overlay(.white.opacity(0.08)).padding(.vertical, 11)
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "cable.connector")
                        .foregroundStyle(.cyan)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Device Tunnel").font(.caption.weight(.semibold))
                            HStack(alignment: .top, spacing: 5) {
                                Circle()
                                    .fill(tunnelAvailable == true ? .green : .orange)
                                    .frame(width: 6, height: 6)
                                    .padding(.top, 3)
                                Text(tunnelAvailable == true
                                    ? "10.7.1.1:62078 · Live · Local SSL"
                                    : "10.7.1.1:62078 · Pairing required")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .layoutPriority(1)
                            }
                        }
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            if tunnelAvailable != true {
                                Button("Import") { showingPairingImport = true }
                                    .font(.caption.weight(.semibold))
                                    .buttonStyle(.bordered)
                            }
                            Button {
                                Task { await checkTunnel() }
                            } label: {
                                if checkingTunnel {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Test").font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(checkingTunnel)
                        }
                    }
                }
            }
            .padding(14)
            .vaultGlassSurface(cornerRadius: 20)
        }
    }

    var utilityRows: some View {
        VStack(spacing: 0) {
            NavigationLink { CertificateHandoffView(container: container) } label: {
                Label("Certificate Handoff", systemImage: "airplayvideo")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            Divider().overlay(.white.opacity(0.08)).padding(.leading, 44)
            HStack {
                Label("Pinned Hosts", systemImage: "pin.fill").font(.subheadline.weight(.medium))
                Spacer()
                Text("\(DNSConfigManager().state().pinnedHostCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .vaultGlassSurface(cornerRadius: 20)
    }

    var profileSwitcherSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(walletIdentities) { identity in
                        Button {
                            setActive(identity)
                            showingProfileSwitcher = false
                        } label: {
                            HStack(spacing: 10) {
                                Circle().fill(identity.isHealthy ? .green : .red).frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(identity.title).foregroundStyle(.primary)
                                    Text(identity.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if identity.id == activeIdentity?.id {
                                    Image(systemName: "checkmark").foregroundStyle(.cyan)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Signing identities")
                }
                Section {
                    Button {
                        Task { await checkAllCertificates() }
                    } label: {
                        HStack {
                            Label("Verify All Certificates", systemImage: "checkmark.shield")
                            Spacer()
                            if isCheckingAll { ProgressView().controlSize(.small) } else {
                                Text(verificationSummary).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(isCheckingAll || certificates.isEmpty)
                    Toggle("Require Face ID to open KagiStore", isOn: $appLockEnabled)
                    Button("Manage Apple ID accounts") { showingProfileSwitcher = false; showingAppleIDSheet = true }
                    Button("Settings and vault preferences") {
                        showingProfileSwitcher = false
                        container.tabs.settingsPresented = true
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(vaultBackgroundColor)
            .navigationTitle("Profile & Identities")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showingProfileSwitcher = false } } }
        }
    }
}
