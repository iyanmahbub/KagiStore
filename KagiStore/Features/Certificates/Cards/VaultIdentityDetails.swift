// Copyright (c) KagiStore. All rights reserved.

import Signing
import Storage
import SwiftUI

struct VaultIdentityDetails: View {
    let identity: VaultWalletIdentity
    let signedApps: [StoredLibraryApp]
    let deviceUDID: String
    let lastChecked: Date?
    let onRefresh: () -> Void
    let onDelete: () -> Void
    let onManage: () -> Void
    let onResignAll: () -> Void
    let onExpand: () -> Void
    @AppStorage("certificateRevocationGuardrail")
    private var revocationGuardrail = RevocationGuardrail.blockSigning.rawValue
    @State private var showUDIDs = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("ACTIVE IDENTITY")
                        .font(.caption2.weight(.bold))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                    Text(identity.title)
                        .font(.headline)
                        .lineLimit(2)
                }
                Spacer()
                Button(action: onExpand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Expand identity details")
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading)
                ],
                alignment: .leading,
                spacing: 12
            ) {
                metadataCell("TEAM ID", value: identity.teamID.isEmpty ? "Unavailable" : identity.teamID)
                let appIDValue = identity.kind == .certificate
                    ? "\(identity.teamID.isEmpty ? "Team" : identity.teamID).* (Wildcard)"
                    : "\(identity.account?.registeredAppIDCount ?? 0) registered"
                let deviceValue = identity.certificate.map {
                    $0.provisionsAllDevices ? "All devices" : "\($0.provisionedDevices.count) registered"
                } ?? "Apple ID team"
                metadataCell("APP ID", value: appIDValue)
                metadataCell("DEVICES", value: deviceValue)
                metadataCell(
                    "LAST CHECKED",
                    value: lastChecked?.formatted(.relative(presentation: .named)) ?? "Not checked"
                )
            }
            HStack(spacing: 8) {
                statusBadge(identity.kind == .appleID ? "Session Valid" : "Certificate Valid", okay: identity.isHealthy)
                statusBadge(
                    identity.kind == .appleID ? "Apple ID Team" : "Device UDID Included",
                    okay: identity.kind == .appleID || deviceIncluded
                )
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(capabilities, id: \.self) { capability in
                        Text(capability)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.07), in: Capsule())
                    }
                }
            }
            if let certificate = identity.certificate, !certificate.provisionedDevices.isEmpty {
                DisclosureGroup(isExpanded: $showUDIDs) {
                    ForEach(certificate.provisionedDevices, id: \.self) { udid in
                        Text(udid).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                } label: {
                    Label("Show UDIDs", systemImage: "iphone.gen3")
                        .font(.caption.weight(.semibold))
                }
                .tint(.secondary)
            }
            if !signedApps.isEmpty {
                HStack(spacing: 8) {
                    AppIconStack(apps: signedApps)
                    Text("\(signedApps.count) apps signed")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button("Re-sign All", action: onResignAll)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                }
            }
            HStack(spacing: 8) {
                Button(action: onManage) {
                    Label(
                        identity.kind == .certificate ? "Export .p12" : "Manage Account",
                        systemImage: identity.kind == .certificate ? "square.and.arrow.up" : "person.crop.circle"
                    )
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button(action: onRefresh) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .frame(width: 40)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(identity.kind == .certificate ? "Delete certificate" : "Sign out")
            }
        }
        .padding(16)
        .vaultGlassSurface(cornerRadius: 24)
        .accessibilityElement(children: .contain)
    }

    private var deviceIncluded: Bool {
        guard let certificate = identity.certificate else { return true }
        if certificate.provisionsAllDevices { return true }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else { return false }
        return certificate.provisionedDevices.contains { UDIDMatcher.normalizeUDID($0) == normalized }
    }

    private var capabilities: [String] {
        guard let certificate = identity.certificate else { return ["Apple Developer", "Anisette v3", "App IDs"] }
        var values = [certificate.distributionKindRaw.capitalized]
        if certificate.provisionsAllDevices { values.append("All Devices") }
        if certificate.appGroups.isEmpty == false { values.append("App Groups") }
        if certificate.entitlementKeys.contains("aps-environment") { values.append("Push Notifications") }
        values.append("Debuggable: \(certificate.entitlementKeys.contains("get-task-allow") ? "Yes" : "No")")
        return values
    }

    private func metadataCell(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.9)
                .foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.medium)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusBadge(_ title: String, okay: Bool) -> some View {
        Label(title, systemImage: okay ? "checkmark.circle.fill" : "xmark.circle.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(okay ? .green : .orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background((okay ? Color.green : Color.orange).opacity(0.12), in: Capsule())
    }
}

struct VaultIdentityDetailSheet: View {
    let identity: VaultWalletIdentity
    let signedApps: [StoredLibraryApp]
    let deviceUDID: String
    let fingerprintSHA256: String
    let onClose: () -> Void
    let onManage: () -> Void
    let onEdit: () -> Void
    let onRefresh: () -> Void
    let onDelete: () -> Void
    let onRevokeCertificate: () -> Void
    let onReminderSettingsChanged: () -> Void
    let namespace: Namespace.ID
    @AppStorage("certificateRevocationGuardrail")
    private var revocationGuardrail = RevocationGuardrail.blockSigning.rawValue
    @AppStorage("defaultBundleIDPrefix") private var defaultBundleIDPrefix = ""
    @AppStorage("expiryRemindersEnabled") private var expiryRemindersEnabled = false
    @AppStorage("expiryReminderHours") private var expiryReminderHours = 24
    @GestureState private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Capsule().fill(.white.opacity(0.26)).frame(width: 38, height: 5)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(.white.opacity(0.09), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close identity details")
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .gesture(DragGesture(minimumDistance: 10).updating($dragOffset) { value, state, _ in
                if value.translation.height > 0 { state = value.translation.height }
            }.onEnded { value in
                if value.translation.height > 110 { onClose() }
            })
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    WalletIdentityCard(
                        identity: identity,
                        isActive: true,
                        signedApps: signedApps,
                        onTap: {},
                        onExpand: {}
                    )
                        .matchedGeometryEffect(id: "vault-hero-\(identity.id)", in: namespace)
                        .allowsHitTesting(false)
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Identity details").font(.title2.bold())
                            Spacer()
                            if identity.certificate != nil {
                                Button("Edit", systemImage: "pencil", action: onEdit).font(.caption.weight(.semibold))
                            }
                        }
                        detailRow(
                            identity.certificate == nil ? "Apple ID" : "Common Name",
                            identity.certificate?.name ?? identity.title
                        )
                        if let certificate = identity.certificate, certificate.name != identity.title {
                            detailRow("Nickname", identity.title)
                        }
                        detailRow(
                            "Team",
                            identity.account?.teamName ?? identity.certificate?.teamName ?? "Apple Developer"
                        )
                        detailRow("Team ID", identity.teamID.isEmpty ? "Unavailable" : identity.teamID)
                        if let certificate = identity.certificate {
                            detailRow("Serial Number", certificate.serialNumberHex ?? "Unavailable")
                            detailRow(
                                "SHA-256 Fingerprint",
                                fingerprintSHA256.isEmpty ? "Loading from Keychain…" : fingerprintSHA256
                            )
                            detailRow("Issued", certificate.importedAt.formatted(date: .abbreviated, time: .shortened))
                            detailRow(
                                "Expires",
                                certificate.expirationDate?.formatted(date: .abbreviated, time: .shortened)
                                    ?? "Unavailable"
                            )
                            if !certificate.provisionedDevices.isEmpty {
                                DisclosureGroup("Show UDIDs") {
                                    ForEach(certificate.provisionedDevices, id: \.self) { udid in
                                        Text(udid)
                                            .font(.caption2.monospaced())
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            if !certificate.entitlementKeys.isEmpty {
                                Text("Entitlements").font(.headline)
                                FlowPills(items: certificate.entitlementKeys)
                            }
                            detailRow("OCSP policy", "Status is checked on demand; revoked identities are flagged")
                            Button(action: onRefresh) { Label("Verify OCSP", systemImage: "checkmark.shield") }
                                .buttonStyle(.bordered)
                            Picker("Revocation policy", selection: $revocationGuardrail) {
                                Text("Block").tag(RevocationGuardrail.blockSigning.rawValue)
                                Text("Warn").tag(RevocationGuardrail.warnBeforeSigning.rawValue)
                                Text("Allow").tag(RevocationGuardrail.allow.rawValue)
                            }
                            .pickerStyle(.segmented)
                            TextField("Default Bundle ID prefix", text: $defaultBundleIDPrefix)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.caption)
                        } else if let account = identity.account {
                            detailRow("Registered App IDs", "\(account.registeredAppIDCount)")
                            detailRow("Weekly creation limit", "\(account.maxWeeklyAppIDs) new App IDs / week")
                            detailRow(
                                "Anisette server",
                                account.anisetteServerURL.host ?? account.anisetteServerURL.absoluteString
                            )
                            detailRow("Updated", account.updatedAt.formatted(date: .abbreviated, time: .shortened))
                            Text("Secrets stay in the protected Keychain. Remove this identity to sign out.")
                                .font(.footnote).foregroundStyle(.secondary)
                            if !account.certificateSerialNumber.isEmpty {
                                Button(role: .destructive, action: onRevokeCertificate) {
                                    Label("Revoke Development Certificate", systemImage: "xmark.shield.fill")
                                }
                                .buttonStyle(.bordered)
                            }
                            Button(action: onManage) {
                                Label("Generate / Replace Certificate", systemImage: "arrow.clockwise.circle")
                            }
                            .buttonStyle(.bordered)
                            Toggle("Expiry notifications", isOn: $expiryRemindersEnabled)
                                .onChange(of: expiryRemindersEnabled) { _, _ in onReminderSettingsChanged() }
                            Picker("Alert before expiry", selection: $expiryReminderHours) {
                                Text("6 hours").tag(6)
                                Text("24 hours").tag(24)
                            }
                            .disabled(!expiryRemindersEnabled)
                            .onChange(of: expiryReminderHours) { _, _ in onReminderSettingsChanged() }
                        }
                        if !signedApps.isEmpty {
                            Text("Signed apps").font(.headline)
                            ForEach(signedApps) { app in Label(app.name, systemImage: "app.fill").font(.subheadline) }
                        }
                        HStack {
                            Button(action: onManage) {
                                Label(
                                    identity.kind == .certificate ? "Export .p12" : "Manage Apple ID",
                                    systemImage: "person.crop.circle"
                                )
                            }
                            .buttonStyle(.bordered)
                            Button(role: .destructive, action: onDelete) {
                                Label(
                                    identity.kind == .certificate ? "Delete" : "Sign Out",
                                    systemImage: "trash"
                                )
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(18)
                    .vaultGlassSurface(cornerRadius: 24)
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 96)
            }
        }
        .background(Color(red: 0.035, green: 0.04, blue: 0.05).ignoresSafeArea())
        .offset(y: max(0, dragOffset))
        .transition(.opacity)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.caption)
        .padding(.vertical, 3)
    }

}
