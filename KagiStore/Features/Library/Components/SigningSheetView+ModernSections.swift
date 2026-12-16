// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import PhotosUI

extension SigningSheetView {
    var sheetIsPro: Bool { signingSheetMode.lowercased() == "pro" }

    private var simpleSectionOrder: [String] {
        let known = ["App Customization", "Extensions & App Groups", "Capabilities & Tweaks", "Post-Sign"]
        let requested = signingSheetSectionOrder.split(separator: "|").map(String.init)
        let ordered = requested.filter(known.contains) + known.filter { !requested.contains($0) }
        let pinned = Set(signingSheetPinnedSections.split(separator: ",").map(String.init))
        return ordered.sorted { left, right in
            let leftPinned = pinned.contains(left)
            let rightPinned = pinned.contains(right)
            if leftPinned != rightPinned { return leftPinned }
            let leftIndex = ordered.firstIndex(of: left) ?? 0
            let rightIndex = ordered.firstIndex(of: right) ?? 0
            return leftIndex < rightIndex
        }
    }

    @ViewBuilder
    var simpleSigningAccordions: some View {
        ForEach(simpleSectionOrder, id: \.self) { title in
            Section {
                DisclosureGroup(title) {
                    simpleDisclosureContent(title)
                }
            }
        }
    }

    @ViewBuilder
    private func simpleDisclosureContent(_ title: String) -> some View {
        switch title {
        case "App Customization": appCustomizationControls
        case "Extensions & App Groups": extensionsAndGroupsControls
        case "Capabilities & Tweaks": capabilitiesAndTweaksControls
        default: postSignControls
        }
    }

    private var appCustomizationControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Display name", text: $customDisplayName)
            TextField("Bundle identifier", text: $customBundleID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Version", text: $customVersion)
            HStack(spacing: 10) {
                if let data = customIconPNGData, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 9))
                }
                PhotosPicker(selection: $selectedIconPickerItem, matching: .images) {
                    Label(customIconPNGData == nil ? "Choose app icon" : "Replace app icon", systemImage: "photo")
                }
                if customIconPNGData != nil {
                    Button("Remove") { customIconPNGData = nil; selectedIconPickerItem = nil }
                        .font(.caption)
                }
            }
            Toggle("Create a separate clone", isOn: $enableAppCloner)
            if enableAppCloner {
                HStack {
                    TextField("Clone suffix", text: $cloneSuffix)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Apply suffix") { applyCloneSuffix() }
                        .buttonStyle(.bordered)
                }
                if bundleIDCollision {
                    Label("This bundle identifier already exists in your Library.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Button("Choose next available suffix") { chooseAvailableCloneSuffix() }
                        .font(.caption.weight(.semibold))
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical, 6)
    }

    private var extensionsAndGroupsControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if method == .certificate {
                appGroupsControls
                if let entitlementTeamPrefixPreview {
                    Text(entitlementTeamPrefixPreview)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityLabel("Team-prefix entitlement remap preview")
                }
            } else {
                Text("Apple ID entitlements are limited to the active development profile. Unauthorized groups cannot be added.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Picker("Profile mode", selection: Binding(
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
            Divider()
            Text("Extension profiles").font(.subheadline.weight(.semibold))
            if embeddedExtensionIdentifiers.isEmpty {
                Text(extensionProfileLoadError ?? "No embedded app extensions were found.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(embeddedExtensionIdentifiers, id: \.self) { identifier in
                    Toggle(isOn: Binding(
                        get: { !strippedExtensionIdentifiers.contains(identifier) },
                        set: { keep in
                            if keep { strippedExtensionIdentifiers.remove(identifier) }
                            else { strippedExtensionIdentifiers.insert(identifier) }
                        }
                    )) {
                        Text(identifier).font(.caption.monospaced()).lineLimit(2)
                    }
                    if method == .certificate && !strippedExtensionIdentifiers.contains(identifier) {
                        Picker("Profile", selection: Binding(
                            get: { selectedExtensionProfileIDs[identifier] },
                            set: { selectedExtensionProfileIDs[identifier] = $0 }
                        )) {
                            Text("Main profile when authorized").tag(Optional<UUID>.none)
                            ForEach(extensionProfileCandidates) { candidate in
                                Text("\(candidate.name) · \(candidate.teamIdentifier ?? "Unknown team")")
                                    .tag(Optional(candidate.id))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }
                Toggle("Remove extensions without a matching profile", isOn: $removeUncoveredExtensions)
            }
        }
        .padding(.vertical, 6)
    }

    private var capabilitiesAndTweaksControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Files sharing", isOn: $enableFilesAccess)
            Toggle("PPQ protection", isOn: $enablePPQProtection)
            Toggle("Strip Watch apps", isOn: $stripWatchApps)
            Toggle("Strip unused localizations", isOn: $stripUnusedLocalizations)
            Toggle("Lower minimum iOS version", isOn: $patchMinimumOS)
            if patchMinimumOS {
                TextField("Minimum iOS", text: $minimumOSVersion)
                    .keyboardType(.decimalPad)
                    .textFieldStyle(.roundedBorder)
            }
            if method == .certificate {
                Picker("Entitlement preset", selection: $selectedEntitlementPreset) {
                    ForEach(SigningEntitlementPreset.allCases) { preset in Text(preset.title).tag(preset) }
                }
                Text("Only entitlements explicitly granted by the selected profile can be signed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Enable tweak injection", isOn: $enableElleKitForSigning)
            if tweaks.isEmpty {
                Text("Import a tweak package from the Library before selecting it here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tweaks) { tweak in
                    Toggle(isOn: Binding(
                        get: { selectedTweakIDs.contains(tweak.id) },
                        set: { selected in
                            if selected { selectedTweakIDs.insert(tweak.id) }
                            else { selectedTweakIDs.remove(tweak.id) }
                        }
                    )) {
                        VStack(alignment: .leading) {
                            Text(tweak.name)
                            Text(tweak.fileURL.pathExtension.uppercased())
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Text("Orphaned load commands and unsupported tweak formats are checked during preflight.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var postSignControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Install After Signing", isOn: $installAfterSigning)
            Toggle("Delete unsigned archive after successful signing", isOn: $deleteUnsignedAfterSigning)
            Text("Deletion occurs only after the signed artifact is saved and the installation handoff has returned successfully. It never runs for a failed or cancelled signing job.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Export name: \(safeExportName).ipa")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    private var appGroupsControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if authorizedAppGroups.isEmpty {
                Text("No App Groups are authorized by the selected profile.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(authorizedAppGroups, id: \.self) { group in
                    Toggle(isOn: Binding(
                        get: { selectedAppGroups.contains(group) },
                        set: { enabled in
                            if enabled { selectedAppGroups.insert(group) }
                            else { selectedAppGroups.remove(group) }
                            hasUnauthorizedManualAppGroup = false
                        }
                    )) {
                        Text(group).font(.caption.monospaced())
                    }
                }
            }
            HStack {
                TextField("Add group.* identifier", text: $manualAppGroupInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") { addManualAppGroup() }
                    .disabled(manualAppGroupInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if hasUnauthorizedManualAppGroup {
                Label("Not authorized by this profile. Signing is locked until the value is removed or authorized.", systemImage: "lock.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
            } else if let manualAppGroupMessage {
                Text(manualAppGroupMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var bundleIDCollision: Bool {
        let target = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !target.isEmpty && target != app.bundleIdentifier.lowercased()
            && (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>()))?.contains {
                $0.id != app.id && $0.bundleIdentifier.lowercased() == target
            } == true
    }

    private var safeExportName: String {
        let stem = "\(customDisplayName) \(customVersion)"
            .components(separatedBy: CharacterSet(charactersIn: "/\\:\0"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "Signed App" : stem
    }

    func applyCloneSuffix() {
        let suffix = cloneSuffix.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !suffix.isEmpty else { return }
        let base = app.bundleIdentifier
        if !customBundleID.hasSuffix(".\(suffix)") {
            customBundleID = "\(base).\(suffix)"
        }
        enableAppCloner = true
    }

    func chooseAvailableCloneSuffix() {
        let apps = (try? modelContext.fetch(FetchDescriptor<StoredLibraryApp>())) ?? []
        let existing = Set(apps.map { $0.bundleIdentifier.lowercased() })
        let base = app.bundleIdentifier
        var candidate = max(2, Int(cloneSuffix) ?? 2)
        while existing.contains("\(base).\(candidate)".lowercased()) { candidate += 1 }
        cloneSuffix = String(candidate)
        customBundleID = "\(base).\(candidate)"
        enableAppCloner = true
    }

    func addManualAppGroup() {
        let value = manualAppGroupInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard MobileProvisionParser.isValidAppGroupIdentifier(value) else {
            hasUnauthorizedManualAppGroup = true
            manualAppGroupMessage = "Enter a concrete group.* identifier without wildcards."
            return
        }
        guard MobileProvisionParser.isAppGroupIdentifierAuthorized(value, by: authorizedAppGroups) else {
            hasUnauthorizedManualAppGroup = true
            manualAppGroupMessage = "Not authorized by the selected provisioning profile."
            return
        }
        selectedAppGroups.insert(value)
        hasUnauthorizedManualAppGroup = false
        manualAppGroupMessage = nil
        manualAppGroupInput = ""
    }
}

struct SigningPreflightStatusPill: View {
    let report: PreSignValidationReport?
    let issueMessage: String?
    let diskSpaceMessage: String?
    let onRun: () -> Void
    let onCleanup: () -> Void
    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBlocked: Bool {
        report?.canProceed == false || issueMessage != nil || diskSpaceMessage?.hasPrefix("Not enough") == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if report == nil { onRun() } else { isExpanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isBlocked ? "xmark.shield.fill" : (report == nil ? "checklist" : "checkmark.shield.fill"))
                        .foregroundStyle(isBlocked ? Color.red : (report == nil ? Color.orange : Color.green))
                    Text(isBlocked ? "Preflight needs attention" : (report == nil ? "Run safety preflight" : "Preflight ready"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if report != nil { Image(systemName: isExpanded ? "chevron.up" : "chevron.down").font(.caption2) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityHint(report == nil ? "Runs archive, encryption, profile, device, and disk checks." : "Shows preflight findings.")

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let report {
                        Label("Mach-O encryption: \(report.isFairPlayEncrypted ? "detected" : "not detected")", systemImage: report.isFairPlayEncrypted ? "lock.fill" : "lock.open.fill")
                        if let match = report.udidMatch {
                            Label(match.provisionsAllDevices || match.isDeviceIncluded ? "Profile matches this device" : "Profile does not include this device", systemImage: match.provisionsAllDevices || match.isDeviceIncluded ? "checkmark.circle" : "xmark.circle")
                        }
                        ForEach(report.issues) { issue in
                            Label(issue.message, systemImage: issue.severity == .error ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                        }
                    }
                    if let issueMessage { Label(issueMessage, systemImage: "xmark.circle.fill").foregroundStyle(.red) }
                    if let diskSpaceMessage { Label(diskSpaceMessage, systemImage: "internaldrive").foregroundStyle(diskSpaceMessage.hasPrefix("Not enough") ? Color.red : Color.gray) }
                    if diskSpaceMessage?.hasPrefix("Not enough") == true {
                        Button("Clear disposable cache and recheck", systemImage: "trash", action: onCleanup)
                            .font(.caption.weight(.semibold))
                    }
                    Text("Archive paths are structurally audited before extraction. Certificate, profile, and device checks are refreshed for each signing run.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .crystalSurface(cornerRadius: 14, tint: isBlocked ? .red : AppTheme.accent)
                Button("Run checks again", action: onRun)
                    .font(.caption.weight(.semibold))
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isExpanded)
    }
}

struct SigningInstallRouteBar: View {
    let osVersion: String
    let hasPairingRecord: Bool
    let hasRemotePairingRecord: Bool

    private var routeTitle: String {
        switch PairingWorkflowSelector.select(forOSVersion: osVersion) {
        case .onDevicePairing:
            "On-device pairing workflow required"
        case .remotePairingRequired:
            hasRemotePairingRecord ? "Remote pairing route ready" : "HTTPS Manifest fallback · .rppairing record required"
        case .pairingFileImport:
            hasPairingRecord ? "Pairing record route available · tunnel preferred" : "HTTPS Manifest fallback · no pairing file"
        case .unsupportedVersion:
            "HTTPS Manifest fallback · OS pairing unsupported"
        }
    }

    private var routeSymbol: String {
        switch PairingWorkflowSelector.select(forOSVersion: osVersion) {
        case .onDevicePairing: "iphone.gen3.radiowaves.left.and.right"
        case .remotePairingRequired where hasRemotePairingRecord: "cable.connector"
        case .pairingFileImport where hasPairingRecord: "cable.connector"
        case .remotePairingRequired, .pairingFileImport, .unsupportedVersion: "network"
        }
    }

    var body: some View {
        Label(routeTitle, systemImage: routeSymbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            .accessibilityLabel("Installation route: \(routeTitle). The route is confirmed when installation starts.")
    }
}
