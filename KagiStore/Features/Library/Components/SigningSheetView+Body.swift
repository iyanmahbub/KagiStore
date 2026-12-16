// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import PhotosUI
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SigningSheetView {
    private var signingForm: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 8) {
                    SigningSheetAppHeader(
                        app: app,
                        archiveURL: app.resolveArchiveURL(for: app.originalArchiveURL) ?? app.resolvedArchiveURL
                    )
                    Menu {
                        Button("Reset to Original IPA", systemImage: "arrow.uturn.backward") {
                            showingResetConfirmation = true
                        }
                        Button("Customize Sheet", systemImage: "slider.horizontal.3") {
                            showingCustomizeSheet = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 44)
                    }
                    .accessibilityLabel("More signing sheet options")
                }
            }
            Section {
                SigningCapsuleSelector(
                    title: "Signing sheet mode",
                    options: [SigningCapsuleOption(title: "Simple", value: "simple"), SigningCapsuleOption(title: "Pro", value: "pro")],
                    selection: $signingSheetMode
                )
                SigningCapsuleSelector(
                    title: "Signing engine",
                    options: [
                        SigningCapsuleOption(title: "Auto", value: SigningEngineMode.automatic.rawValue),
                        SigningCapsuleOption(title: "Core", value: SigningEngineMode.core.rawValue),
                        SigningCapsuleOption(title: "Native", value: SigningEngineMode.native.rawValue),
                        SigningCapsuleOption(title: "Standard", value: SigningEngineMode.standard.rawValue)
                    ],
                    selection: $preferredSigningEngine
                )
                Text(signingEngineDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if sheetIsPro {
                    Toggle("Allow Auto to try the next available engine", isOn: $autoFallbackEnabled)
                        .font(.caption)
                }
            } header: { Text("Signing Mode") }
            Section {
                SigningIdentityCard(
                    method: method,
                    certificate: certificates.first(where: { $0.id == selectedCertificateID }),
                    account: appleIDAccounts.first(where: { $0.id == selectedAppleIDAccountID }),
                    liveRevocationStatus: liveRevocationStatusForCard,
                    onTap: { showingIdentitySwitcher = true }
                )
                if hasIdentityChangedFromSignedArtifact {
                    Label("This identity differs from the one used for the saved signed app. App data may not carry over when installed.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if method == .certificate, selectedCertificateIsRevoked, let healthyAlternateCertificate {
                    Button("Switch to healthy certificate: \(healthyAlternateCertificate.name)", systemImage: "arrow.triangle.swap") {
                        selectSigningIdentity(.certificate, healthyAlternateCertificate.id)
                    }
                    .font(.caption.weight(.semibold))
                }
            } header: { Text("Identity") }
            Section {
                SigningQuickPresetBar(apply: applyQuickPreset)
            } header: { Text("Quick Presets") }
            if sheetIsPro {
                proSigningSections
            } else {
                simpleSigningAccordions
            }
            if let appleIDCooldownUntil, appleIDCooldownUntil > .now {
                Section {
                    SigningServiceCooldownCard(
                        until: appleIDCooldownUntil,
                        canSwitchOffline: offlineSigningCertificate != nil,
                        onSwitchOffline: {
                            if let certificate = offlineSigningCertificate {
                                selectSigningIdentity(.certificate, certificate.id)
                            }
                        }
                    )
                }
            }
            Section {
                SigningPreflightStatusPill(
                    report: preflightReport,
                    issueMessage: preflightErrorMessage,
                    diskSpaceMessage: diskSpaceStatusMessage,
                    onRun: { Task { await runPreflight() } },
                    onCleanup: cleanSigningCache
                )
                SigningInstallRouteBar(
                    osVersion: UIDevice.current.systemVersion,
                    hasPairingRecord: hasPairingRecord,
                    hasRemotePairingRecord: hasRemotePairingRecord
                )
                Text("Install After Signing is off by default. The selected route is confirmed at handoff time.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } header: { Text("Preflight & Route") }
            if sheetIsPro {
                SigningPreflightSection(
                    report: preflightReport,
                    issueMessage: preflightErrorMessage,
                    estimatedDuration: preflightEstimatedDuration,
                    isRunning: isPreflighting || isSigning,
                    onRun: { Task { await runPreflight() } }
                )
            }
            if let signingInfoMessage {
                Section {
                    Label(signingInfoMessage, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Signing Note") }
            }
            if let installTriggeredBundleIdentifier {
                Section {
                    Text("The installation request was handed to iOS. You can open the app after installation completes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Open App", systemImage: "arrow.up.forward.app") {
                        Task {
                            let opened = await container.installationCoordinator.openApp(bundleIdentifier: installTriggeredBundleIdentifier)
                            if !opened { errorMessage = "This app has no URL scheme available for the Open App action." }
                        }
                    }
                } header: { Text("Installation Started") }
            }
            if hasSigningProgress {
                SigningProgressStagesView(
                    logger: container.diagnostics,
                    startedAt: signingStartedAt,
                    onRetry: retryFailedSigningStep
                )
            }
            if showLiveInstallLogs && (isSigning || isPreflighting) {
                LiveInstallConsoleView(logger: container.diagnostics)
            }
            if preflightErrorMessage != nil || errorMessage != nil {
                Section {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red).font(.footnote)
                    }
                    if retryInstallsAfterSigning, lastSignedArtifact != nil {
                        Button("Retry Installation Without Re-signing", systemImage: "arrow.clockwise", action: retryFailedSigningStep)
                    }
                    Button("View Diagnostic Log", systemImage: "text.alignleft") { showingDiagnosticLog = true }
                    Button("Copy Redacted Diagnostic", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = redactedSigningDiagnostic
                    }
                    .font(.footnote)
                }
            }
        }
        .disabled(isSigning || isPreflighting)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SigningGlassActionBar(
                isSigning: isSigning,
                isPreflighting: isPreflighting,
                canSign: hasSelectedIdentity && !isLoadingExtensionIdentifiers && !hasUnauthorizedManualAppGroup
                    && !(diskSpaceStatusMessage?.hasPrefix("Not enough") ?? false)
                    && !(method == .appleID && (appleIDCooldownUntil ?? .distantPast) > .now),
                installAfterSigning: installAfterSigning,
                startedAt: signingStartedAt,
                logger: container.diagnostics,
                onInstallChange: { installAfterSigning = $0 },
                onSign: { startSigning(installAfterSign: installAfterSigning) },
                onCancel: cancelSigning
            )
            .disabled(false)
        }
    }

    @ViewBuilder
    private var proSigningSections: some View {
        SigningOptionsSection(
            displayName: $customDisplayName,
            bundleIdentifier: $customBundleID,
            version: $customVersion,
            enablesCloning: $enableAppCloner,
            cloneSuffix: $cloneSuffix,
            enablesPPQ: $enablePPQProtection,
            stripsWatchApps: $stripWatchApps,
            stripsLocalizations: $stripUnusedLocalizations
        )
        Section {
            PhotosPicker(selection: $selectedIconPickerItem, matching: .images) {
                Label(customIconPNGData == nil ? "Choose app icon" : "Replace app icon", systemImage: "photo")
            }
            if customIconPNGData != nil { Button("Remove icon") { customIconPNGData = nil; selectedIconPickerItem = nil } }
        } header: { Text("App Icon") }
        RuntimePatchSigningSection(
            appearanceOverride: $appearanceOverride,
            enableFilesAccess: $enableFilesAccess,
            enableLiquidGlassCompatibility: $enableLiquidGlassCompat,
            patchMinimumOS: $patchMinimumOS,
            minimumOSVersion: $minimumOSVersion
        )
        TweakSelectionSection(tweaks: tweaks, selectedTweakIDs: $selectedTweakIDs, enableElleKit: $enableElleKitForSigning)
        appGroupsSection
        if let entitlementTeamPrefixPreview {
            Section {
                Text(entitlementTeamPrefixPreview)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: { Text("Entitlement Remap Preview") }
        }
        Section {
            Picker("Mode", selection: Binding(
                get: { extensionProfileMode },
                set: { mode in
                    extensionProfileMode = mode
                    applyExtensionProfileMode(mode)
                }
            )) {
                Text("Separate Profiles").tag("separateProfiles")
                Text("Main Profile").tag("mainProfile")
                Text("Remove Extensions").tag("removeExtensions")
            }
        } header: { Text("Extension Profile Mode") }
        extensionProfilesSection
        entitlementsSection
        Section {
            Picker("Revocation policy", selection: $revocationGuardrailRaw) {
                Text("Warn").tag(RevocationGuardrail.warnBeforeSigning.rawValue)
                Text("Block").tag(RevocationGuardrail.blockSigning.rawValue)
                Text("Allow").tag(RevocationGuardrail.allow.rawValue)
            }
            Toggle("Show live signing and installation logs", isOn: $showLiveInstallLogs)
        } header: { Text("Advanced safety") }
    }

    var body: some View {
        signingLifecycleView
    }

    @ViewBuilder
    private var signingLifecycleView: some View {
        signingTaskView
            .confirmationDialog(
                "This certificate is revoked",
                isPresented: $showingRevocationConfirmation,
                titleVisibility: .visible
            ) {
                Button("Continue Anyway", role: .destructive) {
                    confirmedRevokedSigning = true
                    startSigning()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(revocationConfirmationMessage)
            }
    }

    @ViewBuilder
    private var signingTaskView: some View {
        signingIdentityChangesView
            .task(id: "\(method.rawValue)-\(selectedCertificateID?.uuidString ?? selectedAppleIDAccountID?.uuidString ?? "none")") {
                await loadAuthorizedAppGroups()
                await refreshSigningIdentityHealth()
            }
            .task(id: app.resolvedOriginalArchiveURL?.absoluteString ?? app.resolvedArchiveURL?.absoluteString ?? "missing-archive") {
                await Task.yield()
                await loadExtensionIdentifiers()
                if startsWithInstall, !Task.isCancelled {
                    installAfterSigning = true
                    startSigning(installAfterSign: true)
                }
            }
    }

    @ViewBuilder
    private var signingIdentityChangesView: some View {
        signingNavigationStack
            .onChange(of: selectedCertificateID) { _, id in
                guard let id else { return }
                let identity = "certificate:\(id.uuidString)"
                activeVaultIdentityID = identity
                UserDefaults.standard.set(
                    identity,
                    forKey: "signingIdentityForBundle.\(app.bundleIdentifier.lowercased())"
                )
            }
            .onChange(of: selectedAppleIDAccountID) { _, id in
                guard let id else { return }
                let identity = "apple-id:\(id.uuidString)"
                activeVaultIdentityID = identity
                UserDefaults.standard.set(
                    identity,
                    forKey: "signingIdentityForBundle.\(app.bundleIdentifier.lowercased())"
                )
            }
            .onChange(of: preferredSigningEngine) { _, _ in
                applyPreferredSigningEngine()
            }
            .onChange(of: autoFallbackEnabled) { _, _ in
                applyPreferredSigningEngine()
            }
            .onChange(of: isSigning) { _, active in
                UIAccessibility.post(notification: .announcement, argument: active ? "Signing started" : "Signing finished")
            }
            .onChange(of: errorMessage) { _, message in
                if let message { UIAccessibility.post(notification: .announcement, argument: message) }
            }
            .onAppear(perform: configureSigningForm)
            .onChange(of: signingDraftData) { _, _ in persistSigningDraft() }
            .onChange(of: selectedIconPickerItem) { _, item in
                guard let item else { return }
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    customIconPNGData = image.pngData()
                }
            }
            .task {
                await refreshInstallRouteState()
                await refreshSigningIdentityHealth()
            }
    }

    @ViewBuilder
    private var signingNavigationStack: some View {
        NavigationStack {
            signingForm
                .navigationTitle("Sign \(app.name)")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showingDiagnosticLog) {
                    ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                        showingDiagnosticLog = false
                    }
                }
                .toolbar { signingToolbarItems }
                .onExitCommand(perform: requestDismiss)
                .sheet(isPresented: $showingIdentitySwitcher) {
                    SigningIdentitySwitcherSheet(
                        certificates: certificates,
                        appleIDAccounts: appleIDAccounts,
                        currentMethod: method,
                        currentCertificateID: selectedCertificateID,
                        currentAppleIDAccountID: selectedAppleIDAccountID,
                        onSelect: selectSigningIdentity
                    )
                }
                .sheet(isPresented: $showingCustomizeSheet) { SigningSectionCustomizationSheet() }
                .confirmationDialog("Reset signing options?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
                    Button("Reset to Original IPA", role: .destructive) { resetSigningOptions() }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Custom name, bundle ID, version, clone, entitlements, and profile choices will be cleared.") }
                .confirmationDialog("Signing is active", isPresented: $showingDismissConfirmation, titleVisibility: .visible) {
                    Button("Cancel Signing and Close", role: .destructive) { cancelSigning(); dismiss() }
                    Button("Keep Signing", role: .cancel) {}
                } message: { Text("The current job will be asked to cancel and its temporary profile staging will be cleaned up.") }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.regularMaterial)
                .presentationCornerRadius(30)
        }
    }

    @ToolbarContentBuilder
    private var signingToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { requestDismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showLiveInstallLogs.toggle()
            } label: {
                Image(systemName: showLiveInstallLogs ? "waveform.path" : "waveform")
            }
            .accessibilityLabel(showLiveInstallLogs ? "Hide live install logs" : "Show live install logs")
            .accessibilityHint("Controls the optional live signing and installation console.")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button { startSigning(installAfterSign: true) } label: {
                if isSigning { ProgressView() } else { Text("Sign & Install") }
            }
            .disabled(isSigning || isPreflighting || isLoadingExtensionIdentifiers || !hasSelectedIdentity
                || hasUnauthorizedManualAppGroup
                || (method == .appleID && (appleIDCooldownUntil ?? .distantPast) > .now))
            .keyboardShortcut(.return, modifiers: [.command])
        }
    }

    private func configureSigningForm() {
        enableAppCloner = startsWithAppCloner
        customDisplayName = app.name
        let prefix = defaultBundleIDPrefix.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let suffix = defaultBundleIDSuffix.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        customBundleID = ([prefix, app.bundleIdentifier, suffix].filter { !$0.isEmpty })
            .joined(separator: ".")
        customVersion = app.version
        customEntitlementsXML = app.customEntitlementsXML ?? ""
        selectedEntitlementPreset = customEntitlementsXML.isEmpty
            ? SigningEntitlementPreset(rawValue: defaultEntitlementPreset) ?? .profileDefaults : .custom
        enablePPQProtection = ppqProtectionByDefault
        enableFilesAccess = defaultEnableFilesAccess
        enableLiquidGlassCompat = defaultLiquidGlassCompatibility
        stripWatchApps = defaultStripWatchApps
        stripUnusedLocalizations = defaultStripUnusedLocalizations
        removeUncoveredExtensions = extensionSigningPolicy == "removeUncovered"
        let preferredTeam = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeVaultValue = String(activeVaultIdentityID.split(separator: ":", maxSplits: 1).last ?? "")
        let activeVaultUUID = UUID(uuidString: activeVaultValue)
        let activeVaultCertificateID = activeVaultIdentityID.hasPrefix("certificate:")
            ? activeVaultUUID.flatMap { id in certificates.first(where: { $0.id == id })?.id }
            : nil
        let activeVaultAccountID = activeVaultIdentityID.hasPrefix("apple-id:")
            ? activeVaultUUID.flatMap { id in appleIDAccounts.first(where: { $0.id == id })?.id }
            : nil
        let configuredCertificateID = UUID(uuidString: defaultCertificateID)
            .flatMap { id in certificates.first(where: { $0.id == id })?.id }
        let configuredAccountID = UUID(uuidString: defaultAppleIDAccountID)
            .flatMap { id in appleIDAccounts.first(where: { $0.id == id })?.id }
        let signedAppleIDEmail = app.signingIdentityName?
            .replacingOccurrences(of: "Apple ID (", with: "")
            .replacingOccurrences(of: ")", with: "")
        let appStickyIdentityID: UUID? = app.originKind == "signed"
            ? (app.signedViaAppleID
                ? appleIDAccounts.first(where: { $0.appleIDEmail == signedAppleIDEmail })?.id
                : app.signedCertificateID.flatMap { id in certificates.first(where: { $0.id == id })?.id })
            : nil
        let preferredTeamCertificateID = certificates.first {
            $0.teamIdentifier == preferredTeam && $0.revocationStatus.isUsableForSigning
        }?.id
        let preferredTeamAccountID = appleIDAccounts.first { $0.teamIdentifier == preferredTeam }?.id
        let rememberedIdentity = UserDefaults.standard.string(
            forKey: "signingIdentityForBundle.\(app.bundleIdentifier.lowercased())"
        )
        let rememberedCertificateID = rememberedIdentity.flatMap { value -> UUID? in
            guard value.hasPrefix("certificate:"),
                  let id = UUID(uuidString: String(value.dropFirst("certificate:".count))) else { return nil }
            return certificates.first(where: { $0.id == id })?.id
        }
        let rememberedAccountID = rememberedIdentity.flatMap { value -> UUID? in
            guard value.hasPrefix("apple-id:"),
                  let id = UUID(uuidString: String(value.dropFirst("apple-id:".count))) else { return nil }
            return appleIDAccounts.first(where: { $0.id == id })?.id
        }
        let preferredID = appStickyIdentityID
            ?? rememberedCertificateID
            ?? rememberedAccountID
            ?? activeVaultCertificateID
            ?? activeVaultAccountID
            ?? configuredCertificateID
            ?? configuredAccountID
            ?? preferredTeamCertificateID
            ?? preferredTeamAccountID
        selectedCertificateID = preferredID.flatMap { id in certificates.first(where: { $0.id == id })?.id }
        selectedAppleIDAccountID = preferredID.flatMap { id in
            appleIDAccounts.first(where: { $0.id == id })?.id
        }
        selectSigningIdentityAutomatically(preferredID: preferredID)
        let resolvedIdentityKey = method == .certificate
            ? selectedCertificateID.map { "certificate:\($0.uuidString)" }
            : selectedAppleIDAccountID.map { "apple-id:\($0.uuidString)" }
        hasIdentityChangedFromSignedArtifact = app.originKind == "signed"
            && signedArtifactIdentityKey.map { $0 != resolvedIdentityKey } == true
        lastSigningIdentityKey = resolvedIdentityKey
        selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
        applyPreferredSigningEngine()
        restoreSigningDraft()
        applyPreferredSigningEngine()
        Task { await adoptExplicitProfileAppIDAsDefault() }
    }

}
