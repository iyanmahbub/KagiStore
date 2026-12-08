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
    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("preferredSigningEngine") var preferredSigningEngine = "automatic"
    @AppStorage("ppqProtectionEnabled") var ppqProtectionByDefault = false
    @AppStorage("defaultSigningTeamID") var defaultSigningTeamID = ""
    @AppStorage("defaultEntitlementPreset") var defaultEntitlementPreset = "profileDefaults"
    @AppStorage("multiAppleIDEnabled") var multiAppleIDEnabled = true
    @AppStorage("extensionSigningPolicy") var extensionSigningPolicy = "keepMatch"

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
    @State var removeUncoveredExtensions = false
    @State var isLoadingExtensionIdentifiers = false
    @State var extensionProfileLoadError: String?
    @State var customEntitlementsXML = ""
    @State var selectedEntitlementPreset: SigningEntitlementPreset = .profileDefaults
    @State var isSigning = false
    @State var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                SigningIdentitySection(
                    certificates: certificates,
                    appleIDAccounts: appleIDAccounts,
                    method: $method,
                    selectedCertificateID: $selectedCertificateID,
                    selectedAppleIDAccountID: $selectedAppleIDAccountID,
                    deviceUDID: $deviceUDID,
                    allowMultipleAppleIDs: multiAppleIDEnabled
                )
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
                TweakSelectionSection(tweaks: tweaks, selectedTweakIDs: $selectedTweakIDs)
                appGroupsSection
                extensionProfilesSection
                entitlementsSection

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Sign \(app.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await runSigning() }
                    } label: {
                        if isSigning { ProgressView() } else { Text("Sign Now") }
                    }
                    .disabled(isSigning || isLoadingExtensionIdentifiers || !hasSelectedIdentity)
                }
            }
            .onAppear {
                customDisplayName = app.name
                customBundleID = app.bundleIdentifier
                customVersion = app.version
                customEntitlementsXML = app.customEntitlementsXML ?? ""
                selectedEntitlementPreset = customEntitlementsXML.isEmpty
                    ? SigningEntitlementPreset(rawValue: defaultEntitlementPreset) ?? .profileDefaults : .custom
                enablePPQProtection = ppqProtectionByDefault
                removeUncoveredExtensions = extensionSigningPolicy == "removeUncovered"
                let preferredTeam = defaultSigningTeamID.trimmingCharacters(in: .whitespacesAndNewlines)
                selectedCertificateID = certificates.first(where: {
                    $0.teamIdentifier == preferredTeam && $0.revocationStatus.isUsableForSigning
                })?.id ?? certificates.first(where: { $0.revocationStatus.isUsableForSigning })?.id
                    ?? certificates.first?.id
                selectedAppleIDAccountID = appleIDAccounts.first(where: {
                    $0.teamIdentifier == preferredTeam
                })?.id ?? appleIDAccounts.first?.id
                switch preferredSigningEngine {
                case "certificate": method = .certificate
                case "appleID" where selectedAppleIDAccountID != nil: method = .appleID
                default:
                    if selectedCertificateID == nil && selectedAppleIDAccountID != nil {
                        method = .appleID
                    }
                }
                selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
            }
            .task(id: "\(method.rawValue)-\(selectedCertificateID?.uuidString ?? "none")") {
                await loadAuthorizedAppGroups()
            }
            .task(id: (app.originalArchiveURL ?? app.archiveURL)?.absoluteString ?? "missing-archive") {
                await loadExtensionIdentifiers()
            }
        }
    }
}

/// Failures surfaced by the signing sheet before reaching a signer.
enum SigningSheetError: LocalizedError {
    case missingCertificateCredentials
    case missingAppleIDSession

    var errorDescription: String? {
        switch self {
        case .missingCertificateCredentials:
            "Selected certificate credentials could not be read from Keychain."
        case .missingAppleIDSession:
            "Free Apple ID session is unavailable. Sign in again from Certificates."
        }
    }
}
