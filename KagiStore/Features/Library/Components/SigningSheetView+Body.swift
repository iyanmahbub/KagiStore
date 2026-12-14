// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SigningSheetView {
    private var signingForm: some View {
        Form {
            Section("Signing Engine") {
                Text(signingSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Picker("Engine", selection: $preferredSigningEngine) {
                    Text("Auto").tag(SigningEngineMode.automatic.rawValue)
                    Text("Core").tag(SigningEngineMode.core.rawValue)
                    Text("Native").tag(SigningEngineMode.native.rawValue)
                    Text("Standard").tag(SigningEngineMode.standard.rawValue)
                }
                Text(signingEngineDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("Auto-Fallback", isOn: $autoFallbackEnabled)
            }
            SigningIdentitySection(
                certificates: certificates,
                appleIDAccounts: appleIDAccounts,
                method: $method,
                selectedCertificateID: $selectedCertificateID,
                selectedAppleIDAccountID: $selectedAppleIDAccountID,
                deviceUDID: $deviceUDID,
                allowMultipleAppleIDs: multiAppleIDEnabled
            )
            if startsWithTweaks {
                Section("Discover · Tweak Signing") {
                    Text(
                        "Review enabled tweaks before signing. No new tweak is added without your selection."
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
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
            RuntimePatchSigningSection(
                appearanceOverride: $appearanceOverride,
                enableFilesAccess: $enableFilesAccess,
                enableLiquidGlassCompatibility: $enableLiquidGlassCompat,
                patchMinimumOS: $patchMinimumOS,
                minimumOSVersion: $minimumOSVersion
            )
            TweakSelectionSection(
                tweaks: tweaks,
                selectedTweakIDs: $selectedTweakIDs,
                enableElleKit: $enableElleKitForSigning
            )
            appGroupsSection
            extensionProfilesSection
            entitlementsSection
            Section {
                Button("Sign Only", systemImage: "signature") {
                    Task { await runSigning() }
                }
                .disabled(isSigning || isPreflighting || isLoadingExtensionIdentifiers || !hasSelectedIdentity)
            }
            SigningPreflightSection(
                report: preflightReport,
                issueMessage: preflightErrorMessage,
                isRunning: isPreflighting || isSigning,
                onRun: { Task { await runPreflight() } }
            )
            if let signingInfoMessage {
                Section("Signing Note") {
                    Label(signingInfoMessage, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let installTriggeredBundleIdentifier {
                Section("Installation Started") {
                    Text(
                        "The installation request was handed to iOS. "
                            + "You can open the app after installation completes."
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Open App", systemImage: "arrow.up.forward.app") {
                        Task {
                            let opened = await container.installationCoordinator.openApp(
                                bundleIdentifier: installTriggeredBundleIdentifier
                            )
                            if !opened {
                                errorMessage = "This app has no URL scheme available for the Open App action."
                            }
                        }
                    }
                }
            }
            if hasSigningProgress {
                SigningProgressStagesView(
                    logger: container.diagnostics,
                    startedAt: signingStartedAt,
                    onRetry: { Task { await runSigning(installAfterSign: retryInstallsAfterSigning) } }
                )
            }
            if showLiveInstallLogs && (isSigning || isPreflighting) {
                LiveInstallConsoleView(logger: container.diagnostics)
            }
            if preflightErrorMessage != nil || errorMessage != nil {
                Section {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                    Button("View Diagnostic Log", systemImage: "text.alignleft") {
                        showingDiagnosticLog = true
                    }
                }
            }
        }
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
                    Task { await runSigning() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The certificate may be rejected by devices or services. "
                    + "Continue only if you understand the risk.")
            }
    }

    @ViewBuilder
    private var signingTaskView: some View {
        signingIdentityChangesView
            .task(id: "\(method.rawValue)-\(selectedCertificateID?.uuidString ?? "none")") {
                await loadAuthorizedAppGroups()
            }
            .task(id: app.resolvedOriginalArchiveURL?.absoluteString ?? app.resolvedArchiveURL?.absoluteString ?? "missing-archive") {
                await Task.yield()
                await loadExtensionIdentifiers()
                if startsWithInstall, !Task.isCancelled {
                    await runSigning(installAfterSign: true)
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
            .onAppear(perform: configureSigningForm)
    }

    @ViewBuilder
    private var signingNavigationStack: some View {
        NavigationStack {
            signingForm
                .disabled(isSigning || isPreflighting)
                .navigationTitle("Sign \(app.name)")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showingDiagnosticLog) {
                    ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                        showingDiagnosticLog = false
                    }
                }
                .toolbar { signingToolbarItems }
        }
    }

    @ToolbarContentBuilder
    private var signingToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
                .disabled(isSigning || isPreflighting)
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
            Button {
                Task { await runSigning(installAfterSign: true) }
            } label: {
                if isSigning { ProgressView() } else { Text("Express Sign & Install") }
            }
            .disabled(isSigning || isPreflighting || isLoadingExtensionIdentifiers || !hasSelectedIdentity)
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
        let preferredID = rememberedCertificateID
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
        selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
        applyPreferredSigningEngine()
        Task { await adoptExplicitProfileAppIDAsDefault() }
    }

}
