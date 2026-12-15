// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Local HTTPS installation controls, trust exports, and the optional external-manifest fallback.
struct HTTPSInstallerSectionView: View {
    let libraryApps: [StoredLibraryApp]
    @Binding var selectedAppID: UUID?
    let hasImportedTLSIdentity: Bool
    @Binding var tlsIdentityPassword: String
    @Binding var advertisedHost: String
    let trustProfileURL: URL?
    let rootCertificateURL: URL?
    @Binding var externalManifestEnabled: Bool
    @Binding var externalManifestURLText: String
    let installationSession: LocalInstallationSession?
    let installationState: LocalInstallationState
    let hasActiveSession: Bool
    let isWorking: Bool
    let localInstallEntitlementsAvailable: Bool
    let onImportIdentity: () -> Void
    let onExportTrustProfile: () -> Void
    let onExportRootCertificate: () -> Void
    let onStart: () -> Void
    let onStop: () -> Void

    @Environment(\.openURL) private var openURL
    @AppStorage("installationHandoffDelaySeconds") private var handoffDelaySeconds = 0
    @State private var isOpeningHandoff = false
    @State private var handoffTask: Task<Void, Never>?

    private var isUsingExternalManifest: Bool { externalManifestEnabled }

    var body: some View {
        Section {
            signedAppPicker
            trustExports
            identityAndHostControls
            externalManifestControls
            installationSessionControls
            installerStatusControls
        } header: {
            Text("Local HTTPS Installer")
        }
        .onChange(of: installationSession) { _, _ in
            cancelPendingHandoff()
        }
        .onDisappear(perform: cancelPendingHandoff)
    }

    private var signedAppPicker: some View {
        Picker("Signed IPA", selection: $selectedAppID) {
            Text("Choose an app").tag(nil as UUID?)
            ForEach(libraryApps.filter { $0.originKind == "signed" }) { app in
                Text("\(app.name) · \(app.version)").tag(Optional(app.id))
            }
        }
        .disabled(isWorking || hasActiveSession)
    }

    private var trustExports: some View {
        Group {
            Button("Export local CA trust profile", action: onExportTrustProfile)
                .disabled(isWorking)
            if let trustProfileURL {
                ShareLink(item: trustProfileURL) {
                    Label("Share trust profile (.mobileconfig)", systemImage: "square.and.arrow.up")
                }
            }
            Button("Export local CA certificate", action: onExportRootCertificate)
                .disabled(isWorking)
            if let rootCertificateURL {
                ShareLink(item: rootCertificateURL) {
                    Label("Share root certificate (.cer)", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    private var identityAndHostControls: some View {
        Group {
            Button(
                hasImportedTLSIdentity ? "Replace TLS identity" : "Import optional TLS identity (.p12)",
                action: onImportIdentity
            )
                .disabled(isWorking || hasActiveSession)
            if hasImportedTLSIdentity {
                SecureField("TLS identity password", text: $tlsIdentityPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasActiveSession)
            }
            TextField("Advertised host", text: $advertisedHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(hasActiveSession)
            if let hostIssue = LoopbackHTTPSHost.validationIssue(for: advertisedHost) {
                Label(hostIssue, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Text(
                hasImportedTLSIdentity
                    ? "The imported identity must be system-trusted and match the advertised host. "
                        + "The local CA profile below is only for identities generated on this device."
                    : "A device-only identity is generated for localhost and the selected host. "
                        + "Install the removable local CA profile and enable full trust in "
                        + "Settings > General > About > Certificate Trust Settings on each verifying device."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
            if !localInstallEntitlementsAvailable {
                Label(
                    "This build lacks iOS local-install entitlements. The HTTPS server may start, "
                        + "but iOS can reject its installation handoff; use an external manifest "
                        + "on devices that enforce this policy.",
                    systemImage: "info.circle"
                )
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var externalManifestControls: some View {
        Group {
            Toggle("Use externally hosted manifest", isOn: $externalManifestEnabled)
                .disabled(isWorking || hasActiveSession)
            if isUsingExternalManifest {
                TextField("HTTPS manifest URL", text: $externalManifestURLText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(hasActiveSession)
            }
        }
    }

    private var installationSessionControls: some View {
        Group {
            if let installationSession {
                Button {
                    if isOpeningHandoff {
                        handoffTask?.cancel()
                    } else {
                        scheduleHandoff(to: installationSession.installationURL)
                    }
                } label: {
                    Label(
                        isOpeningHandoff ? "Cancel handoff" : "Open iOS installation handoff",
                        systemImage: isOpeningHandoff ? "xmark.circle" : "arrow.down.app"
                    )
                }
                .accessibilityHint(
                    isOpeningHandoff
                        ? "Cancels the delayed installation handoff."
                        : "Opens the iOS installation handoff after the configured delay."
                )
                Text(installationSession.installationURL.absoluteString)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }

    private var installerStatusControls: some View {
        Group {
            Text(stateDescription)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button(hasActiveSession ? "Stop HTTPS Installer" : "Start HTTPS Installer") {
                if hasActiveSession { onStop() } else { onStart() }
            }
            .disabled(isWorking || (!hasActiveSession && (
                isUsingExternalManifest
                    ? externalManifestURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    : selectedAppID == nil
            )))
            Text(
                isUsingExternalManifest
                    ? "The external HTTPS manifest must point to an IPA URL reachable by the installing device."
                    : "The local listener works offline. Opening the iOS installation handoff remains "
                        + "subject to device policy and signing requirements."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @MainActor
    private func scheduleHandoff(to url: URL) {
        isOpeningHandoff = true
        handoffTask = Task { @MainActor in
            defer {
                handoffTask = nil
                isOpeningHandoff = false
            }
            if handoffDelaySeconds > 0 {
                do {
                    try await Task.sleep(for: .seconds(Int64(handoffDelaySeconds)))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            openURL(url) { accepted in
                guard !accepted, let manifestURL = installationSession?.manifestURL else { return }
                openURL(manifestURL)
            }
        }
    }

    @MainActor
    private func cancelPendingHandoff() {
        handoffTask?.cancel()
        handoffTask = nil
        isOpeningHandoff = false
    }

    private var stateDescription: String {
        switch installationState {
        case .idle:
            isUsingExternalManifest
                ? "Enter an HTTPS manifest URL to create an external installation handoff."
                : "Ready when a signed app is selected; a host identity is generated on-device if no .p12 is imported."
        case .preparing: "Preparing the temporary installation files…"
        case .serving: "The HTTPS manifest and IPA are available on the local listener."
        case .externalManifest: "An external HTTPS manifest is ready for the installation handoff."
        case .manifestRequested: "The manifest was requested by the installation client."
        case .ipaRequested: "The IPA download has started."
        case .ipaServed: "The IPA was served. iOS reports final installation status separately."
        case .stopped: "The local HTTPS session is stopped."
        case .failed(let reason): "Installer error: \(reason)"
        }
    }
}
