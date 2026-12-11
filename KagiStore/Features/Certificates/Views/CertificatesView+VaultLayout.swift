// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

extension CertificatesView {
    var vaultBackgroundColor: Color { Color(red: 0.043, green: 0.051, blue: 0.063) }
    var vaultBackground: some View {
        ZStack {
            vaultBackgroundColor
            RadialGradient(
                colors: [Color.cyan.opacity(0.10), .clear],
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
                Text("KagiStore Vault").font(.subheadline).foregroundStyle(.secondary)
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
            HStack {
                Button("Import .p12", systemImage: "plus") { showingImportSheet = true }.buttonStyle(.borderedProminent)
                Button("Sign in", systemImage: "person.badge.key") { showingAppleIDSheet = true }.buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vaultGlassSurface(cornerRadius: 26)
    }

    var walletDeck: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SIGNING IDENTITIES").font(.caption2.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
                Spacer()
                Text("\(walletIdentities.count) in vault").font(.caption2.weight(.medium)).foregroundStyle(.tertiary)
            }
            ZStack(alignment: .top) {
                let active = activeIdentity
                let others = walletIdentities.filter { $0.id != active?.id }
                ForEach(Array(others.prefix(3).reversed().enumerated()), id: \.element.id) { item in
                    WalletIdentityCard(
                        identity: item.element,
                        isActive: false,
                        signedApps: signedApps(for: item.element),
                        onTap: { setActive(item.element) },
                        onExpand: {
                            setActive(item.element)
                            openDetails(for: item.element)
                        }
                    )
                        .scaleEffect(1 - Double(item.offset + 1) * 0.035)
                        .offset(y: CGFloat(item.offset + 1) * 13)
                        .zIndex(Double(3 - item.offset))
                        .accessibilityHidden(true)
                }
                if let active {
                    WalletIdentityCard(
                        identity: active,
                        isActive: true,
                        signedApps: signedApps(for: active),
                        onTap: { openDetails(for: active) },
                        onExpand: { openDetails(for: active) }
                    )
                        .matchedGeometryEffect(id: "vault-hero-\(active.id)", in: identityNamespace)
                        .zIndex(4)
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
                HStack(spacing: 10) {
                    Image(systemName: "cable.connector").foregroundStyle(.cyan).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Device Tunnel").font(.caption.weight(.semibold))
                        HStack(spacing: 5) {
                            Circle().fill(tunnelAvailable == true ? .green : .orange).frame(width: 6, height: 6)
                            Text(tunnelAvailable == true
                                ? "10.7.0.1:62078 · Live · Local SSL"
                                : "10.7.0.1:62078 · Pairing required")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 2)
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
                Section("Signing identities") {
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
