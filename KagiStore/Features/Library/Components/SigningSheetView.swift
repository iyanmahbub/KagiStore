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

/// Signing configuration sheet: Certificate or Free Apple ID selection, App Cloner,
/// PPQ protection, IPA Slimmer, tweak injection, and custom entitlements XML.
struct SigningSheetView: View {
    let app: StoredLibraryApp
    let container: AppContainer
    var startsWithAppCloner = false
    var startsWithTweaks = false
    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("preferredSigningEngine") var preferredSigningEngine = "automatic"
    @AppStorage("autoFallbackEnabled") var autoFallbackEnabled = true
    @AppStorage("enableElleKitForSigning") var enableElleKitForSigning = true
    @AppStorage(DiagnosticPreferences.liveInstallConsoleKey)
    var showLiveInstallLogs = DiagnosticPreferences.liveInstallConsoleDefault
    @AppStorage("signingRetryCount") var signingRetryCount = 1
    @AppStorage("ppqProtectionEnabled") var ppqProtectionByDefault = false
    @AppStorage("defaultSigningTeamID") var defaultSigningTeamID = ""
    @AppStorage("defaultCertificateID") var defaultCertificateID = ""
    @AppStorage("defaultAppleIDAccountID") var defaultAppleIDAccountID = ""
    @AppStorage("defaultBundleIDPrefix") var defaultBundleIDPrefix = ""
    @AppStorage("defaultBundleIDSuffix") var defaultBundleIDSuffix = ""
    @AppStorage("defaultEnableFilesAccess") var defaultEnableFilesAccess = false
    @AppStorage("defaultLiquidGlassCompatibility") var defaultLiquidGlassCompatibility = false
    @AppStorage("defaultStripWatchApps") var defaultStripWatchApps = true
    @AppStorage("defaultStripUnusedLocalizations") var defaultStripUnusedLocalizations = false
    @AppStorage("defaultEntitlementPreset") var defaultEntitlementPreset = "profileDefaults"
    @AppStorage("multiAppleIDEnabled") var multiAppleIDEnabled = true
    @AppStorage("extensionSigningPolicy") var extensionSigningPolicy = "keepMatch"
    @AppStorage("certificateRevocationGuardrail") var revocationGuardrailRaw = RevocationGuardrail.blockSigning.rawValue

    @State var method: SigningMethod = .certificate
    @State var selectedCertificateID: UUID?
    @State var selectedAppleIDAccountID: UUID?
    @State var customDisplayName = ""
    @State var customBundleID = ""
    @State var customVersion = ""
    @State var enableAppCloner = false
    @State var cloneSuffix = "2"
    @State var enablePPQProtection = false
    @State var stripWatchApps = true
    @State var stripUnusedLocalizations = false
    @State var appearanceOverride: AppearanceOverride = .automatic
    @State var enableFilesAccess = false
    @State var enableLiquidGlassCompat = false
    @State var patchMinimumOS = false
    @State var minimumOSVersion = "15.0"
    @State var selectedTweakIDs: Set<UUID> = []
    @State var authorizedAppGroups: [String] = []
    @State var selectedAppGroups: Set<String> = []
    @State var embeddedExtensionIdentifiers: [String] = []
    @State var selectedExtensionProfileIDs: [String: UUID] = [:]
    @State var strippedExtensionIdentifiers: Set<String> = []
    @State var removeUncoveredExtensions = false
    @State var preflightReport: PreSignValidationReport?
    @State var preflightErrorMessage: String?
    @State var isPreflighting = false
    @State var isLoadingExtensionIdentifiers = false
    @State var extensionProfileLoadError: String?
    @State var customEntitlementsXML = ""
    @State var selectedEntitlementPreset: SigningEntitlementPreset = .profileDefaults
    @State var isSigning = false
    @State var confirmedRevokedSigning = false
    @State var showingRevocationConfirmation = false
    @State var showingDiagnosticLog = false
    @State var diagnosticEventID: UUID?
    @State var errorMessage: String?

    private var signingEngineDescription: String {
        switch SigningEngineMode(persistedValue: preferredSigningEngine) {
        case .standard:
            "Standard signs with an imported .p12 certificate and matching profile."
        case .native:
            "Native handles Free Apple ID authentication and development-profile provisioning."
        case .core:
            "Core is the in-house signing boundary; until its IPA backend is active, "
                + "fallback uses Native then Standard."
        case .automatic:
            "Auto prefers Core when active, then Native for Free Apple ID provisioning, then Standard."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Signing Engine") {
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
                if showLiveInstallLogs && (isSigning || isPreflighting) {
                    LiveInstallConsoleView(logger: container.diagnostics)
                }
                if preflightErrorMessage != nil {
                    Section {
                        Button("View Diagnostic Log", systemImage: "text.alignleft") {
                            showingDiagnosticLog = true
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                        Button("View Diagnostic Log", systemImage: "text.alignleft") {
                            showingDiagnosticLog = true
                        }
                    }
                }
            }
            .disabled(isSigning || isPreflighting)
            .navigationTitle("Sign \(app.name)")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingDiagnosticLog) {
                ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                    showingDiagnosticLog = false
                }
            }
            .toolbar {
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
            .onChange(of: preferredSigningEngine) { _, _ in
                applyPreferredSigningEngine()
            }
            .onChange(of: autoFallbackEnabled) { _, _ in
                applyPreferredSigningEngine()
            }
            .onAppear {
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
                let configuredCertificateID = UUID(uuidString: defaultCertificateID)
                    .flatMap { id in certificates.first(where: { $0.id == id })?.id }
                let configuredAccountID = UUID(uuidString: defaultAppleIDAccountID)
                    .flatMap { id in appleIDAccounts.first(where: { $0.id == id })?.id }
                let preferredTeamCertificateID = certificates.first {
                    $0.teamIdentifier == preferredTeam && $0.revocationStatus.isUsableForSigning
                }?.id
                let preferredTeamAccountID = appleIDAccounts.first { $0.teamIdentifier == preferredTeam }?.id
                selectedCertificateID = configuredCertificateID ?? preferredTeamCertificateID
                selectedAppleIDAccountID = configuredAccountID ?? preferredTeamAccountID
                let preferredID = configuredCertificateID
                    ?? configuredAccountID
                    ?? preferredTeamCertificateID
                    ?? preferredTeamAccountID
                selectSigningIdentityAutomatically(preferredID: preferredID)
                selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
                applyPreferredSigningEngine()
            }
            .task(id: "\(method.rawValue)-\(selectedCertificateID?.uuidString ?? "none")") {
                await loadAuthorizedAppGroups()
            }
            .task(id: (app.originalArchiveURL ?? app.archiveURL)?.absoluteString ?? "missing-archive") {
                await loadExtensionIdentifiers()
            }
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
    }

    private func selectSigningIdentityAutomatically(preferredID: UUID?) {
        let now = Date()
        let requiresAdvancedEntitlements = selectedEntitlementPreset == .custom
            || !customEntitlementsXML.isEmpty
            || enablePPQProtection
        let candidates = certificates.map { certificate in
            SigningIdentityCandidate(
                id: certificate.id,
                kind: .certificate,
                isUsable: certificate.revocationStatus.isUsableForSigning
                    && (certificate.expirationDate ?? .distantFuture) > now,
                supportsAdvancedEntitlements: !certificate.isAppleIDGenerated,
                expiresAt: certificate.expirationDate
            )
        } + appleIDAccounts.map { account in
            SigningIdentityCandidate(
                id: account.id,
                kind: .appleID,
                isUsable: account.expirationDate > now
                    && account.registeredAppIDCount < account.maxWeeklyAppIDs,
                supportsAdvancedEntitlements: false,
                activeAppCount: account.registeredAppIDCount,
                availableAppSlots: max(0, account.maxWeeklyAppIDs - account.registeredAppIDCount),
                expiresAt: account.expirationDate
            )
        }
        guard let selected = SigningIdentityAutoSelector.select(
            from: candidates,
            preferredID: preferredID,
            requiresAdvancedEntitlements: requiresAdvancedEntitlements
        ) else { return }
        switch selected.kind {
        case .certificate:
            selectedCertificateID = selected.id
            method = .certificate
        case .appleID:
            selectedAppleIDAccountID = selected.id
            method = .appleID
        }
    }

    private func applyPreferredSigningEngine() {
        let mode = SigningEngineMode(persistedValue: preferredSigningEngine)
        if preferredSigningEngine != mode.rawValue {
            preferredSigningEngine = mode.rawValue
        }
        let hasUsableCertificate = certificates.contains {
            $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantFuture) > .now
        }
        let hasAppleIDAccount = selectedAppleIDAccountID != nil
        let order = mode.signingPlan(
            coreIsActive: SigningEngineMode.coreIsAvailable,
            hasNativeIdentity: hasAppleIDAccount,
            hasStandardIdentity: hasUsableCertificate,
            fallbackEnabled: autoFallbackEnabled
        )
        switch order.first {
        case .native:
            method = .appleID
        case .standard:
            method = .certificate
        case .core, .automatic, .none:
            if mode == .native {
                method = .appleID
            } else if mode == .standard {
                method = .certificate
            } else {
                method = hasAppleIDAccount ? .appleID : .certificate
            }
        }
    }
}

/// Failures surfaced by the signing sheet before reaching a signer.
enum SigningSheetError: LocalizedError {
    case missingCertificateCredentials
    case missingAppleIDSession
    case coreEngineUnavailable
    case noUsableIdentity

    var errorDescription: String? {
        switch self {
        case .missingCertificateCredentials:
            "Selected certificate credentials could not be read from Keychain."
        case .missingAppleIDSession:
            "Free Apple ID session is unavailable. Sign in again from Certificates."
        case .coreEngineUnavailable:
            "The in-house Core IPA signer is not active in this build. Enable fallback to use Native or Standard."
        case .noUsableIdentity:
            "Add a Free Apple ID account or import an active signing certificate to continue."
        }
    }
}
