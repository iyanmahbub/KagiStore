// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO
import PhotosUI
import Signing
import SigningModels
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import os

private typealias SigningSheetTask = Task<Void, Never>

private struct SigningIdentitySelectionFact: Sendable {
    let id: UUID
    let kind: SigningIdentityKind
    let isUsable: Bool
    let supportsAdvancedEntitlements: Bool
    let activeAppCount: Int
    let teamIdentifier: String
    let expiresAt: Date?
}

/// Signing configuration sheet: Certificate or Free Apple ID selection, App Cloner,
/// PPQ protection, IPA Slimmer, tweak injection, and custom entitlements XML.
struct SigningSheetView: View {
    let app: StoredLibraryApp
    let container: AppContainer
    var startsWithAppCloner = false
    var startsWithTweaks = false
    var startsWithInstall = false

    init(
        app: StoredLibraryApp,
        container: AppContainer,
        startsWithAppCloner: Bool = false,
        startsWithTweaks: Bool = false,
        startsWithInstall: Bool = false
    ) {
        self.app = app
        self.container = container
        self.startsWithAppCloner = startsWithAppCloner
        self.startsWithTweaks = startsWithTweaks
        self.startsWithInstall = startsWithInstall
        SigningSheetPresentationTrace.record("init", appID: app.id)
    }
    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) var reduceMotion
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
    @State var signingOperation: SigningSheetTask?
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
    @State var profileLockedBundleIdentifier: String?
    @State var preflightReport: PreSignValidationReport?
    @State var preflightErrorMessage: String?
    @State var preflightEstimatedDuration: String?
    @State var isPreflighting = false
    @State var isLoadingSigningContext = true
    @State var isLoadingExtensionIdentifiers = false
    @State var diskSpaceStatusMessage: String?
    @State var resolvedSigningArchiveURL: URL?
    @State var signingArchiveSizeBytes: Int64?
    @State var signingArchiveIconData: Data?
    @State var preflightTask: SigningSheetTask?
    @State var profileLoaderTask: SigningSheetTask?
    @State var extensionLoaderTask: SigningSheetTask?
    @State var identityHealthTask: SigningSheetTask?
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
    @State var selectedSigningDetent: PresentationDetent = .height(250)
    @State var signingProgressFraction = 0.0
    @State var signingProgressStage = "Preparing IPA"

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

    @MainActor
    func selectSigningIdentityAutomatically(preferredID: UUID?) async {
        SigningSheetPresentationTrace.record("identity-selection-start", appID: app.id)
        defer { SigningSheetPresentationTrace.record("identity-selection-end", appID: app.id) }
        let now = Date()
        let requiresAdvancedEntitlements = selectedEntitlementPreset == .custom
            || !customEntitlementsXML.isEmpty
            || enablePPQProtection
        let certificateFacts = certificates.map {
            SigningIdentitySelectionFact(
                id: $0.id,
                kind: .certificate,
                isUsable: $0.revocationStatus.isUsableForSigning
                    && ($0.expirationDate ?? .distantFuture) > now,
                supportsAdvancedEntitlements: !$0.isAppleIDGenerated,
                activeAppCount: 0,
                teamIdentifier: "",
                expiresAt: $0.expirationDate
            )
        }
        let accountFacts = appleIDAccounts.map {
            SigningIdentitySelectionFact(
                id: $0.id,
                kind: .appleID,
                isUsable: $0.expirationDate > now,
                supportsAdvancedEntitlements: false,
                activeAppCount: $0.registeredAppIDCount,
                teamIdentifier: $0.teamIdentifier,
                expiresAt: $0.expirationDate
            )
        }
        let selectionTask = Task.detached(priority: .userInitiated) {
            let candidates = certificateFacts.map { fact in
                SigningIdentityCandidate(
                    id: fact.id,
                    kind: fact.kind,
                    isUsable: fact.isUsable,
                    supportsAdvancedEntitlements: fact.supportsAdvancedEntitlements,
                    expiresAt: fact.expiresAt
                )
            } + accountFacts.map { fact in
                let quota = AppleIDAppIDUsageLedger.status(teamIdentifier: fact.teamIdentifier)
                return SigningIdentityCandidate(
                    id: fact.id,
                    kind: fact.kind,
                    isUsable: fact.isUsable,
                    supportsAdvancedEntitlements: false,
                    activeAppCount: fact.activeAppCount,
                    availableAppSlots: quota.remaining,
                    expiresAt: fact.expiresAt
                )
            }
            return SigningIdentityAutoSelector.select(
                from: candidates,
                preferredID: preferredID,
                requiresAdvancedEntitlements: requiresAdvancedEntitlements
            )
        }
        let selected = await withTaskCancellationHandler {
            await selectionTask.value
        } onCancel: {
            selectionTask.cancel()
        }
        guard !Task.isCancelled, let selected else { return }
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
        guard !isRestoringSigningDraft else { return }
        let normalizedValue = preferredSigningEngine.trimmingCharacters(in: .whitespacesAndNewlines)
        let mode = SigningEngineMode(persistedValue: normalizedValue)
        if normalizedValue != mode.rawValue {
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

/// Short-lived timing diagnostics for proving the signing sheet's presentation path is nonblocking.
enum SigningSheetPresentationTrace {
    private static let logger = Logger(subsystem: "com.kagistore.app", category: "SigningSheetPresentation")
    private static let ledger = SigningSheetTraceLedger()

    static func record(_ event: String, appID: UUID) {
        let now = Date()
        let elapsed = ledger.record(event, appID: appID, at: now)
        let elapsedText = elapsed.map { String(format: "%.1f", $0 * 1_000) } ?? "n/a"
        logger.debug("signing-sheet event=\(event, privacy: .public) app=\(appID.uuidString, privacy: .public) msSinceTap=\(elapsedText, privacy: .public)")
    }

    static func recordFirstBodyEvaluation(appID: UUID) {
        guard ledger.markBodyEvaluated(appID) else { return }
        record("body-first-evaluation", appID: appID)
    }

    static func clear(appID: UUID) {
        ledger.clear(appID)
    }
}

private final class SigningSheetTraceLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var tapDates: [UUID: Date] = [:]
    private var bodyEvaluatedAppIDs: Set<UUID> = []

    func record(_ event: String, appID: UUID, at date: Date) -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        if event == "tap-trigger" { tapDates[appID] = date }
        return tapDates[appID].map { date.timeIntervalSince($0) }
    }

    func markBodyEvaluated(_ appID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return bodyEvaluatedAppIDs.insert(appID).inserted
    }

    func clear(_ appID: UUID) {
        lock.lock()
        tapDates[appID] = nil
        bodyEvaluatedAppIDs.remove(appID)
        lock.unlock()
    }
}
