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

/// Signing configuration sheet: Certificate or Free Apple ID selection, App Cloner,
/// PPQ protection, IPA Slimmer, tweak injection, and custom entitlements XML.
struct SigningSheetView: View {
    let app: StoredLibraryApp
    let container: AppContainer
    var startsWithAppCloner = false
    var startsWithTweaks = false
    var startsWithInstall = false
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
    @AppStorage("activeVaultIdentityID") var activeVaultIdentityID = ""
    @AppStorage("defaultBundleIDPrefix") var defaultBundleIDPrefix = ""
    @AppStorage("defaultBundleIDSuffix") var defaultBundleIDSuffix = ""
    @AppStorage("defaultEnableFilesAccess") var defaultEnableFilesAccess = false
    @AppStorage("defaultLiquidGlassCompatibility") var defaultLiquidGlassCompatibility = false
    @AppStorage("defaultStripWatchApps") var defaultStripWatchApps = false
    @AppStorage("defaultStripUnusedLocalizations") var defaultStripUnusedLocalizations = false
    @AppStorage("defaultEntitlementPreset") var defaultEntitlementPreset = "profileDefaults"
    @AppStorage("multiAppleIDEnabled") var multiAppleIDEnabled = true
    @AppStorage("extensionSigningPolicy") var extensionSigningPolicy = "keepMatch"
    @AppStorage("certificateRevocationGuardrail") var revocationGuardrailRaw = RevocationGuardrail.warnBeforeSigning.rawValue
    @AppStorage("signingSheetMode") var signingSheetMode = "simple"
    @AppStorage("signingSheetSectionOrder") var signingSheetSectionOrder = "App Customization|Extensions & App Groups|Capabilities & Tweaks|Post-Sign"
    @AppStorage("signingSheetPinnedSections") var signingSheetPinnedSections = "App Customization,Extensions & App Groups,Capabilities & Tweaks,Post-Sign"
    @AppStorage("deleteUnsignedAfterSigning") var deleteUnsignedAfterSigning = false

    @State var installAfterSigning = false
    @State var showingIdentitySwitcher = false
    @State var showingCustomizeSheet = false
    @State var showingResetConfirmation = false
    @State var showingDismissConfirmation = false
    @State var hasUnauthorizedManualAppGroup = false
    @State var manualAppGroupInput = ""
    @State var manualAppGroupMessage: String?
    @State var hasPairingRecord = false
    @State var hasRemotePairingRecord = false
    @State var signingOperation: Task<Void, Never>?
    @State var liveRevocationStatusForCard: RevocationStatus?
    @State var lastSigningIdentityKey: String?
    @State var isRestoringSigningDraft = false
    @State var hasIdentityChangedFromSignedArtifact = false
    @State var appleIDCooldownUntil: Date?

    @State var method: SigningMethod = .certificate
    @State var selectedCertificateID: UUID?
    @State var selectedAppleIDAccountID: UUID?
    @State var customDisplayName = ""
    @State var customBundleID = ""
    @State var customVersion = ""
    @State var customIconPNGData: Data?
    @State var selectedIconPickerItem: PhotosPickerItem?
    @State var enableAppCloner = false
    @State var cloneSuffix = "2"
    @State var enablePPQProtection = false
    @State var stripWatchApps = false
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
    @State var extensionProfileMode = "separateProfiles"
    @State var preflightReport: PreSignValidationReport?
    @State var preflightErrorMessage: String?
    @State var preflightEstimatedDuration: String?
    @State var isPreflighting = false
    @State var isLoadingExtensionIdentifiers = false
    @State var extensionProfileLoadError: String?
    @State var customEntitlementsXML = ""
    @State var selectedEntitlementPreset: SigningEntitlementPreset = .profileDefaults
    @State var isSigning = false
    @State var hasSigningProgress = false
    @State var signingStartedAt = Date()
    @State var retryInstallsAfterSigning = false
    @State var confirmedRevokedSigning = false
    @State var liveRevocationStatusForSigning: RevocationStatus?
    @State var showingRevocationConfirmation = false
    @State var showingDiagnosticLog = false
    @State var diagnosticEventID: UUID?
    @State var errorMessage: String?
    @State var installTriggeredBundleIdentifier: String?
    @State var signingInfoMessage: String?
    @State var stripsUnauthorizedExtensionsByPolicy = false
    @State var successfulSigningEngine: SigningEngineMode?
    @State var coreRevokedCurrentCertificate = false
    @State var lastSignedArtifact: SignedArchiveArtifact?
    @State var lastSignedRecord: StoredLibraryApp?

    var signingSummary: String {
        let identity: String
        switch method {
        case .certificate:
            identity = selectedCertificateID.flatMap { id in certificates.first { $0.id == id }?.name } ?? "No certificate"
        case .appleID:
            identity = selectedAppleIDAccountID.flatMap { id in appleIDAccounts.first { $0.id == id }?.appleIDEmail } ?? "No Apple ID"
        }
        let policy = RevokedCertificateSigningPolicy(rawValue: revocationGuardrailRaw) ?? .warn
        let extensions = embeddedExtensionIdentifiers.count
        return "\(identity) · \(extensions) extension\(extensions == 1 ? "" : "s") · revoked cert: \(policy.rawValue.capitalized)"
    }

    var signingEngineDescription: String {
        switch SigningEngineMode(persistedValue: preferredSigningEngine) {
        case .standard:
            "Standard signs with an imported .p12 certificate and matching profile."
        case .native:
            "Native handles Free Apple ID authentication and development-profile provisioning."
        case .core:
            "Core is an independent C-based IPA signing pipeline with profile-aware nested bundle handling."
        case .automatic:
            "Auto selects an eligible engine and performs fallback only at the app-level coordinator."
        }
    }

    func selectSigningIdentityAutomatically(preferredID: UUID?) {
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
            let quota = AppleIDAppIDUsageLedger.status(teamIdentifier: account.teamIdentifier)
            return SigningIdentityCandidate(
                id: account.id,
                kind: .appleID,
                isUsable: account.expirationDate > now,
                supportsAdvancedEntitlements: false,
                activeAppCount: account.registeredAppIDCount,
                availableAppSlots: quota.remaining,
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

    func applyPreferredSigningEngine() {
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
        case .core:
            method = .certificate
        case .automatic, .none:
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
            "Core requires imported certificate credentials. Enable fallback to use another available signing identity."
        case .noUsableIdentity:
            "Add a Free Apple ID account or import an active signing certificate to continue."
        }
    }
}
