//
//  BatchSigningReviewView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// Per-package preparation and explicit authorization review for batch export.
/// The values passed to DownloadStore are immutable snapshots; changing any
/// control here replaces one value in the draft array before submission.
struct BatchSigningReviewView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore
    @Environment(\.dismiss) private var dismiss

    @State private var packages: [BatchSigningPackage]
    @State private var selectedPresetIDs: [UUID: UUID] = [:]
    @State private var appGroupText: [UUID: String] = [:]
    @State private var entitlementText: [UUID: String] = [:]
    @State private var entitlementErrors: [UUID: String] = [:]
    @State private var injectionTargetID: UUID?
    @State private var showingInjectionPicker = false
    @State private var isSubmitting = false
    @State private var submissionTask: Task<Void, Never>?
    private let preparationWarnings: [String]

    init(packages: [BatchSigningPackage], preparationWarnings: [String] = []) {
        self.preparationWarnings = preparationWarnings
        _packages = State(initialValue: packages)
        _appGroupText = State(
            initialValue: Dictionary(
                uniqueKeysWithValues: packages.map { package in
                    (package.id, (package.appGroups ?? []).sorted().joined(separator: ", "))
                }))
        _entitlementText = State(
            initialValue: Dictionary(
                uniqueKeysWithValues: packages.map { package in
                    (package.id, Self.jsonText(package.entitlementOverrides))
                }))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Each package has its own identity, profile assignments and package options. "
                            + "Nothing is submitted until every package has an explicit, locally "
                            + "compatible certificate and profile selection. Final signing "
                            + "authorization is rechecked by the signing pipeline."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    ForEach(Array(preparationWarnings.enumerated()), id: \.offset) { _, warning in
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                ForEach(packages) { package in
                    packageSection(package)
                }

                Section {
                    ForEach(packages) { package in
                        findingsView(for: package)
                    }
                    Button {
                        submit()
                    } label: {
                        if isSubmitting {
                            ProgressView("Submitting reviewed packages…")
                        } else {
                            Label("Sign and export \(packages.count) package(s)", systemImage: "signature")
                        }
                    }
                    .disabled(isSubmitting || !allPackagesPassPreflight)
                    if isSubmitting {
                        Button("Stop submitting remaining packages", role: .cancel) {
                            submissionTask?.cancel()
                        }
                        .foregroundStyle(.red)
                    }
                    Text(
                        "One package failure does not mark other packages successful or prevent "
                            + "their independent result rows. Retry remains an explicit "
                            + "per-package action in the signing queue."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } header: {
                    Text("Batch preflight")
                }
            }
            .navigationTitle("Review Batch Signing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isSubmitting ? "Stop" : "Cancel") {
                        if isSubmitting { submissionTask?.cancel() } else { dismiss() }
                    }
                }
            }
            .interactiveDismissDisabled(isSubmitting)
            .fileImporter(
                isPresented: $showingInjectionPicker,
                allowedContentTypes: [.data, .folder],
                allowsMultipleSelection: true
            ) { result in
                guard let id = injectionTargetID,
                    let index = packages.firstIndex(where: { $0.id == id })
                else { return }
                switch result {
                case .success(let urls):
                    let current = packages[index]
                    packages[index] = current.replacing(
                        injections: (current.injections + urls).reduce(into: []) { result, url in
                            if !result.contains(url) { result.append(url) }
                        })
                case .failure(let error):
                    downloadStore.reportSigningBatchIssue(
                        "Could not add an injection payload: \(error.localizedDescription)")
                }
                injectionTargetID = nil
            }
        }
    }

    private func packageSection(_ package: BatchSigningPackage) -> some View {
        Section {
            Text("\(package.bundleIdentifier) · SHA-256 \(package.sourceSHA256.prefix(12))…")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            identityPicker(for: package)
            ForEach(package.displaySigningTargets, id: \.self) { target in
                profilePicker(for: package, target: target)
            }

            presetPicker(for: package)
            packageEditControls(for: package)
            injectionControls(for: package)
            injectionOptionControls(for: package)
            appGroupControls(for: package)
            entitlementControls(for: package)
        } header: {
            Text(package.displayName)
        }
    }

    private func identityPicker(for package: BatchSigningPackage) -> some View {
        let assessments = Dictionary(
            uniqueKeysWithValues: SigningPreparationDiagnostics.assessIdentities(
                SigningPreparationDiagnostics.identityInputs(signingStore.identities)
            ).map {
                ($0.id, $0)
            })
        return Picker(
            "Signing certificate",
            selection: binding(
                package,
                get: { $0.identityReference },
                set: { current, reference in
                    current.replacing(identityReference: reference, profileAssignments: [:])
                })
        ) {
            Text("Select certificate explicitly").tag("")
            ForEach(signingStore.identities, id: \.stableReference) { identity in
                let assessment = assessments[identity.stableReference]
                Text("\(identity.label) · \(identity.teamIdentifier ?? "No Team ID")")
                    .tag(identity.stableReference)
                    .disabled(assessment?.isUsable != true)
            }
        }
    }

    private func profilePicker(for package: BatchSigningPackage, target: String) -> some View {
        let identity = signingStore.identities.first {
            $0.stableReference == package.identityReference
        }
        let identityAssessment = SigningPreparationDiagnostics.assessIdentities(
            SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        )
        .first { $0.id == package.identityReference }
        let eligible = compatibleProfiles(
            for: target, package: package, identity: identity,
            identityUsable: identityAssessment?.isUsable == true)
        let pickerTitle =
            target == package.signingTargets.first
            ? "Main profile" : "Profile · \(target)"
        return Picker(
            pickerTitle,
            selection: binding(
                package,
                get: { $0.profileAssignments[target] ?? "" },
                set: { current, uuid in
                    var assignments = current.profileAssignments
                    if uuid.isEmpty {
                        assignments[target] = nil
                    } else {
                        assignments[target] = uuid
                        if target == current.signingTargets.first {
                            for nested in current.displaySigningTargets.dropFirst()
                            where assignments[nested] == uuid {
                                assignments[nested] = nil
                            }
                        }
                    }
                    return current.replacing(profileAssignments: assignments)
                })
        ) {
            Text("Select compatible profile").tag("")
            ForEach(eligible, id: \.uuid) { profile in
                Text("\(profile.name) · \(profile.uuid)").tag(profile.uuid)
            }
        }
        .disabled(identity == nil || identityAssessment?.isUsable != true)
    }

    private func presetPicker(for package: BatchSigningPackage) -> some View {
        Picker(
            "Package Option Preset",
            selection: Binding(
                get: { selectedPresetIDs[package.id]?.uuidString ?? "" },
                set: { rawValue in
                    guard let index = packages.firstIndex(where: { $0.id == package.id }) else { return }
                    guard let presetID = UUID(uuidString: rawValue),
                        let preset = packageOptionsStore.presets.first(where: { $0.id == presetID })
                    else {
                        selectedPresetIDs[package.id] = nil
                        return
                    }
                    do {
                        let presetPackage = try BatchSigningPackage.applying(
                            preset,
                            to: package.sourceURL,
                            sourceSHA256: package.sourceSHA256,
                            displayName: package.displayName,
                            bundleIdentifier: package.bundleIdentifier,
                            extensionBundleIdentifiers: package.extensionBundleIdentifiers,
                            identityReference: package.identityReference,
                            profileAssignments: package.profileAssignments,
                            injections: package.injections,
                            extensionBundlePaths: package.extensionBundlePaths)
                        let retainedAssignments = package.profileAssignments.filter {
                            presetPackage.signingTargets.contains($0.key)
                        }
                        packages[index] = package.replacing(
                            profileAssignments: retainedAssignments,
                            edits: presetPackage.edits ?? PackageEditOptions(),
                            injections: presetPackage.injections,
                            injectionOptions: presetPackage.injectionOptions,
                            appGroups: presetPackage.appGroups ?? [],
                            entitlementOverrides: presetPackage.entitlementOverrides)
                        appGroupText[package.id] = (presetPackage.appGroups ?? []).sorted()
                            .joined(separator: ", ")
                        entitlementText[package.id] = Self.jsonText(presetPackage.entitlementOverrides)
                        entitlementErrors[package.id] = nil
                        selectedPresetIDs[package.id] = preset.id
                    } catch {
                        downloadStore.reportSigningBatchIssue(
                            "Preset ‘\(preset.name)’ could not be applied to "
                                + "\(package.displayName): \(error.localizedDescription)")
                    }
                })
        ) {
            Text("Custom options (no preset)").tag("")
            ForEach(packageOptionsStore.presets.filter(\.isValid)) { preset in
                Text(preset.name).tag(preset.id.uuidString)
            }
        }
    }

    private func packageEditControls(for package: BatchSigningPackage) -> some View {
        Group {
            TextField(
                "Signed display name",
                text: editBinding(
                    package, get: { $0.displayName },
                    set: { options, value in
                        options.displayName = value.isEmpty ? nil : value
                    }))
            TextField(
                "Version (optional)",
                text: editBinding(
                    package, get: { $0.version },
                    set: { options, value in
                        options.version = value.isEmpty ? nil : value
                    }))
            TextField(
                "Main bundle identifier (optional)",
                text: editBinding(
                    package, get: { $0.bundleIdentifier },
                    set: { options, value in
                        options.bundleIdentifier = value.isEmpty ? nil : value
                    }))
            Toggle("Remove app extensions", isOn: editBoolBinding(package, keyPath: \.removePlugins))
            Toggle("Enable file sharing", isOn: editBoolBinding(package, keyPath: \.fileSharing))
            Toggle("Documents in place", isOn: editBoolBinding(package, keyPath: \.documentsInPlace))
        }
    }

    private func injectionControls(for package: BatchSigningPackage) -> some View {
        Group {
            if package.injections.isEmpty {
                Text("Injection payloads · none")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(package.injections, id: \.self) { url in
                    HStack {
                        Text(url.lastPathComponent).lineLimit(1)
                        Toggle(
                            "Enabled",
                            isOn: Binding(
                                get: {
                                    !(package.injectionOptions.disabledPayloadNames?
                                        .contains(url.lastPathComponent) ?? false)
                                },
                                set: { enabled in
                                    var options = package.injectionOptions
                                    var disabled = options.disabledPayloadNames ?? []
                                    if enabled {
                                        disabled.remove(url.lastPathComponent)
                                    } else {
                                        disabled.insert(url.lastPathComponent)
                                    }
                                    options.disabledPayloadNames = disabled.isEmpty ? nil : disabled
                                    update(package.id) { $0.replacing(injectionOptions: options) }
                                })
                        )
                        .labelsHidden()
                        .accessibilityLabel("Enable \(url.lastPathComponent)")
                        Spacer()
                        Button(role: .destructive) {
                            update(package.id) { current in
                                let remaining = current.injections.filter { $0 != url }
                                var options = current.injectionOptions
                                if !remaining.contains(where: { $0.lastPathComponent == url.lastPathComponent }) {
                                    var customPaths = options.customPathsByPayload ?? [:]
                                    var extensionTargets = options.extensionTargetsByPayload ?? [:]
                                    var disabled = options.disabledPayloadNames ?? []
                                    customPaths.removeValue(forKey: url.lastPathComponent)
                                    extensionTargets.removeValue(forKey: url.lastPathComponent)
                                    disabled.remove(url.lastPathComponent)
                                    options.customPathsByPayload = customPaths.isEmpty ? nil : customPaths
                                    options.extensionTargetsByPayload = extensionTargets.isEmpty ? nil : extensionTargets
                                    options.disabledPayloadNames = disabled.isEmpty ? nil : disabled
                                }
                                return current.replacing(injections: remaining, injectionOptions: options)
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("Remove \(url.lastPathComponent)")
                    }
                }
            }
            Button("Add injection payloads…") {
                injectionTargetID = package.id
                showingInjectionPicker = true
            }
        }
    }

    private func injectionOptionControls(for package: BatchSigningPackage) -> some View {
        Group {
            Picker("Injection folder", selection: injectionOptionsBinding(package, keyPath: \.folder)) {
                ForEach(InjectionOptions.Folder.allCases, id: \.self) { folder in
                    Text(folder == .custom ? "Custom app-relative path" : folder.rawValue).tag(folder)
                }
            }
            if package.injectionOptions.folder == .custom {
                TextField(
                    "Default folder (e.g. Frameworks/Injected)",
                    text: Binding(
                        get: { package.injectionOptions.customRelativePath ?? "Frameworks/Injected" },
                        set: { value in
                            var options = package.injectionOptions
                            options.customRelativePath = value
                            update(package.id) { $0.replacing(injectionOptions: options) }
                        }))
                ForEach(
                    package.injections.filter {
                        !["appex", "deb"].contains($0.pathExtension.lowercased())
                    }, id: \.self
                ) { url in
                    TextField(
                        "Path for \(url.lastPathComponent)",
                        text: Binding(
                            get: {
                                package.injectionOptions.customPathsByPayload?[url.lastPathComponent]
                                    ?? package.injectionOptions.customRelativePath
                                    ?? "Frameworks/Injected"
                            },
                            set: { value in
                                var options = package.injectionOptions
                                var paths = options.customPathsByPayload ?? [:]
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                if trimmed.isEmpty {
                                    paths.removeValue(forKey: url.lastPathComponent)
                                } else {
                                    paths[url.lastPathComponent] = trimmed
                                }
                                options.customPathsByPayload = paths.isEmpty ? nil : paths
                                update(package.id) { $0.replacing(injectionOptions: options) }
                            })
                    )
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            }
            Picker("Injection load path", selection: injectionOptionsBinding(package, keyPath: \.loadPath)) {
                ForEach(InjectionOptions.LoadPath.allCases, id: \.self) { path in
                    Text(path.rawValue).tag(path)
                }
            }
            Toggle(
                "Inject into app extensions",
                isOn: Binding(
                    get: { package.injectionOptions.injectIntoExtensions },
                    set: { value in
                        var options = package.injectionOptions
                        options.injectIntoExtensions = value
                        update(package.id) { $0.replacing(injectionOptions: options) }
                    }))
            if package.injectionOptions.injectIntoExtensions {
                ForEach(
                    package.injections.filter {
                        !["appex", "deb"].contains($0.pathExtension.lowercased())
                    }, id: \.self
                ) { url in
                    TextField(
                        "Target extensions for \(url.lastPathComponent)",
                        text: Binding(
                            get: {
                                package.injectionOptions.extensionTargetsByPayload?[url.lastPathComponent]?.joined(separator: ", ") ?? ""
                            },
                            set: { value in
                                var options = package.injectionOptions
                                var targets = options.extensionTargetsByPayload ?? [:]
                                let selected = value.split(separator: ",")
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                if selected.isEmpty {
                                    targets.removeValue(forKey: url.lastPathComponent)
                                } else {
                                    targets[url.lastPathComponent] = selected
                                }
                                options.extensionTargetsByPayload = targets.isEmpty ? nil : targets
                                update(package.id) { $0.replacing(injectionOptions: options) }
                            })
                    )
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            }
        }
    }

    private func injectionOptionsBinding<Value: Hashable>(
        _ package: BatchSigningPackage,
        keyPath: WritableKeyPath<InjectionOptions, Value>
    ) -> Binding<Value> {
        Binding(
            get: {
                (packages.first(where: { $0.id == package.id }) ?? package)
                    .injectionOptions[keyPath: keyPath]
            },
            set: { value in
                guard let current = packages.first(where: { $0.id == package.id }) else { return }
                var options = current.injectionOptions
                options[keyPath: keyPath] = value
                update(package.id) { $0.replacing(injectionOptions: options) }
            })
    }

    private func appGroupControls(for package: BatchSigningPackage) -> some View {
        TextField(
            "App groups (comma separated)",
            text: Binding(
                get: { appGroupText[package.id] ?? "" },
                set: { value in
                    appGroupText[package.id] = value
                    let groups = Set(
                        value.split(whereSeparator: { $0 == "," || $0.isNewline })
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty })
                    update(package.id) { $0.replacing(appGroups: groups) }
                }))
    }

    private func entitlementControls(for package: BatchSigningPackage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Requested entitlement overrides (JSON)")
                .font(.caption.weight(.medium))
            TextEditor(
                text: Binding(
                    get: { entitlementText[package.id] ?? "{}" },
                    set: { value in
                        entitlementText[package.id] = value
                        do {
                            let data = Data(value.utf8)
                            let object = try JSONSerialization.jsonObject(with: data)
                            guard let dictionary = object as? [String: Any] else {
                                throw EntitlementOverrides.ValidationError.propertyListRootIsNotDictionary
                            }
                            let overrides = EntitlementOverrides(dictionary)
                            _ = try overrides.propertyListValues()
                            update(package.id) { $0.replacing(entitlementOverrides: overrides) }
                            entitlementErrors[package.id] = nil
                        } catch {
                            entitlementErrors[package.id] =
                                "Enter a valid JSON object containing property-list values. "
                                + "This draft is not submitted while invalid."
                        }
                    })
            )
            .font(.system(.caption, design: .monospaced))
            .frame(minHeight: 80)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
            if let error = entitlementErrors[package.id] {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func findingsView(for package: BatchSigningPackage) -> some View {
        let blockers = blockingFindings(for: package)
        let warnings = warningFindings(for: package)
        VStack(alignment: .leading, spacing: 5) {
            Text(package.displayName).font(.subheadline.weight(.semibold))
            Text("Authorization blockers")
                .font(.caption.weight(.semibold))
            if blockers.isEmpty {
                Label("No local authorization blocker found", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
            } else {
                ForEach(Array(blockers.enumerated()), id: \.offset) { _, finding in
                    Label(finding, systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
            if !warnings.isEmpty {
                Text("Warnings")
                    .font(.caption.weight(.semibold))
            }
            ForEach(Array(warnings.enumerated()), id: \.offset) { _, finding in
                Label(finding, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
        }
    }

    private var allPackagesPassPreflight: Bool {
        !packages.isEmpty && packages.allSatisfy { blockingFindings(for: $0).isEmpty }
    }

    private func blockingFindings(for package: BatchSigningPackage) -> [String] {
        var findings = BatchSigningPlanValidation.errors(for: [package])
        if let error = entitlementErrors[package.id] { findings.append(error) }
        guard
            let identity = signingStore.identities.first(where: {
                $0.stableReference == package.identityReference
            })
        else {
            if !findings.contains(where: { $0.contains("identity explicitly") }) {
                findings.append("Select a stored signing certificate explicitly.")
            }
            return findings
        }
        let identityAssessment = SigningPreparationDiagnostics.assessIdentities(
            SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        )
        .first { $0.id == package.identityReference }
        if let identityAssessment, !identityAssessment.isUsable {
            findings += identityAssessment.blockers.map(\.message)
        }
        for target in package.displaySigningTargets {
            guard let uuid = package.profileAssignments[target] else { continue }
            guard let profile = signingStore.profiles.first(where: { $0.uuid == uuid }) else {
                findings.append(
                    "Selected profile UUID \(uuid) for \(target) is no longer stored. "
                        + "Select a current profile.")
                continue
            }
            if !profile.signatureVerified {
                findings.append("Profile ‘\(profile.name)’ has no verified Apple CMS signature.")
            }
            if !profile.isValid() {
                findings.append("Profile ‘\(profile.name)’ is expired or not yet valid.")
            }
            if !profile.covers(bundleIdentifier: target) {
                findings.append("Profile ‘\(profile.name)’ does not cover \(target).")
            }
            if !profile.developerCertificates.contains(identity.certificateDER) {
                findings.append(
                    "Profile ‘\(profile.name)’ does not authorize the selected "
                        + "certificate for \(target).")
            }
            if !profile.matches(teamIdentifier: identity.teamIdentifier ?? "") {
                findings.append(
                    "Profile ‘\(profile.name)’ has a different Team ID from the selected "
                        + "certificate.")
            }
            if signingStore.profiles.filter({ $0.uuid == uuid }).count != 1 {
                findings.append("Profile UUID \(uuid) is ambiguous in the imported profile store.")
            }
            let main = package.signingTargets.first
            if target != main, let main, package.profileAssignments[main] == uuid {
                findings.append("Nested target \(target) requires its own explicitly assigned profile UUID.")
            }
            if !profile.isEligible(forDeviceUDID: InstallTargetResolver.storedDeviceUDID()) {
                findings.append("Profile ‘\(profile.name)’ does not provision the selected device for \(target).")
            }
            if profile.signatureVerified, profile.isValid(), profile.covers(bundleIdentifier: target) {
                do {
                    let requested = try package.entitlementOverrides.propertyListValues()
                    _ = try EntitlementsPolicy.resolve(
                        profile: profile,
                        bundleIdentifier: target,
                        requested: requested,
                        appGroups: package.appGroups)
                } catch {
                    findings.append(
                        "Entitlement authorization for \(target) will fail: "
                            + error.localizedDescription)
                }
            }
        }
        return Array(Set(findings)).sorted()
    }

    private func warningFindings(for package: BatchSigningPackage) -> [String] {
        var warnings = [
            "Fresh OCSP, profile authorization and strict signature verification run "
                + "again immediately before signing."
        ]
        if let assessment = SigningPreparationDiagnostics.assessIdentities(
            SigningPreparationDiagnostics.identityInputs(signingStore.identities)
        )
        .first(where: { $0.id == package.identityReference }) {
            warnings += assessment.warnings.map(\.message)
        }
        return Array(Set(warnings)).sorted()
    }

    private func compatibleProfiles(
        for target: String, package: BatchSigningPackage,
        identity: PKCS12Identity?, identityUsable: Bool
    ) -> [ProvisioningProfile] {
        guard let identity, identityUsable else { return [] }
        let main = package.signingTargets.first
        let excluded = target != main ? package.profileAssignments[main ?? ""] : nil
        return SigningPreparationDiagnostics.selectableProfiles(
            for: target,
            profiles: signingStore.profiles,
            identityTeam: identity.teamIdentifier,
            identityCertificateDER: identity.certificateDER,
            identityIsUsable: true,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            requestedEntitlements: (try? package.entitlementOverrides.propertyListValues()) ?? [:],
            selectedAppGroups: package.appGroups,
            excludingProfileUUIDs: excluded.map { Set([$0]) } ?? [])
    }

    private func submit() {
        guard allPackagesPassPreflight else { return }
        isSubmitting = true
        let reviewedPackages = packages
        submissionTask = Task {
            await downloadStore.startBatchSigning(
                packages: reviewedPackages,
                preset: settingsStore.activeSigningPreset,
                policy: settingsStore.effectiveSigningPolicy)
            isSubmitting = false
            submissionTask = nil
            dismiss()
        }
    }

    private func editBinding(
        _ package: BatchSigningPackage,
        get: @escaping (PackageEditOptions) -> String?,
        set: @escaping (inout PackageEditOptions, String) -> Void
    ) -> Binding<String> {
        Binding(
            get: { get(package.edits ?? PackageEditOptions()) ?? "" },
            set: { value in
                updateEdit(package.id) { options in
                    set(&options, value)
                }
            })
    }

    private func editBoolBinding(
        _ package: BatchSigningPackage,
        keyPath: WritableKeyPath<PackageEditOptions, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { (package.edits ?? PackageEditOptions())[keyPath: keyPath] },
            set: { value in updateEdit(package.id) { $0[keyPath: keyPath] = value } })
    }

    private func updateEdit(_ id: UUID, _ mutation: (inout PackageEditOptions) -> Void) {
        guard let index = packages.firstIndex(where: { $0.id == id }) else { return }
        let current = packages[index]
        var edits = current.edits ?? PackageEditOptions()
        mutation(&edits)
        let updatedTargets = edits.signingTargetIdentifiers(
            mainBundleIdentifier: current.bundleIdentifier,
            nestedBundleIdentifiers: current.extensionBundleIdentifiers,
            nestedBundlePaths: current.extensionBundlePaths)
        let retained = current.profileAssignments.filter { updatedTargets.contains($0.key) }
        packages[index] = current.replacing(profileAssignments: retained, edits: edits)
        selectedPresetIDs[id] = nil
    }

    private func binding<Value>(
        _ package: BatchSigningPackage,
        get: @escaping (BatchSigningPackage) -> Value,
        set: @escaping (BatchSigningPackage, Value) -> BatchSigningPackage
    ) -> Binding<Value> {
        Binding(
            get: { get(packages.first(where: { $0.id == package.id }) ?? package) },
            set: { value in update(package.id) { set($0, value) } })
    }

    private func update(_ id: UUID, _ change: (BatchSigningPackage) -> BatchSigningPackage) {
        guard let index = packages.firstIndex(where: { $0.id == id }) else { return }
        packages[index] = change(packages[index])
    }

    private static func jsonText(_ overrides: EntitlementOverrides) -> String {
        guard let values = try? overrides.propertyListValues(),
            JSONSerialization.isValidJSONObject(values),
            let data = try? JSONSerialization.data(
                withJSONObject: values,
                options: [.prettyPrinted, .sortedKeys]),
            let string = String(data: data, encoding: .utf8)
        else { return "{}" }
        return string
    }

}

enum BatchSigningReviewPreparation {
    static func makePackage(sourceURL: URL, report: IPAInspectionReport) -> BatchSigningPackage {
        BatchSigningPackage(
            sourceURL: sourceURL,
            sourceSHA256: report.packageSHA256,
            displayName: report.displayName,
            bundleIdentifier: report.bundleIdentifier,
            extensionBundleIdentifiers: report.extensionInventory.map(\.bundleIdentifier),
            identityReference: "",
            profileAssignments: [:],
            edits: nil,
            extensionBundlePaths: Dictionary(
                report.extensionInventory.compactMap { item in
                    item.relativePath.map { (item.bundleIdentifier, $0) }
                }, uniquingKeysWith: { first, _ in first }))
    }
}
