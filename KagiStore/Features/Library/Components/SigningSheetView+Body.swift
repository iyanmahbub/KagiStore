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
                        fileSizeBytes: signingArchiveSizeBytes,
                        archiveIconData: signingArchiveIconData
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
                    onRun: startPreflight,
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
                    onRun: startPreflight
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
        .disabled(isSigning || isPreflighting || isLoadingSigningContext)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SigningGlassActionBar(
                isSigning: isSigning,
                isPreflighting: isPreflighting,
                canSign: hasSelectedIdentity && !isLoadingSigningContext && !isLoadingExtensionIdentifiers && !hasUnauthorizedManualAppGroup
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
        let hasCustomIcon = customIconPNGData != nil
        SigningOptionsSection(
            displayName: $customDisplayName,
            bundleIdentifier: $customBundleID,
            version: $customVersion,
            enablesCloning: $enableAppCloner,
            cloneSuffix: $cloneSuffix,
            enablesPPQ: $enablePPQProtection,
            stripsWatchApps: $stripWatchApps,
            stripsLocalizations: $stripUnusedLocalizations,
            isBundleIdentifierLocked: profileLockedBundleIdentifier != nil
        )
        Section {
            PhotosPicker(selection: $selectedIconPickerItem, matching: .images) {
                Label(hasCustomIcon ? "Replace app icon" : "Choose app icon", systemImage: "photo")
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
        SigningSheetPresentationTrace.recordFirstBodyEvaluation(appID: app.id)
        return signingLifecycleView
    }

    var shouldAutoExpandSigningSheet: Bool {
        preflightErrorMessage != nil
            || preflightReport?.issues.contains(where: { $0.severity == .error }) == true
            || hasUnauthorizedManualAppGroup
            || (appleIDCooldownUntil ?? .distantPast) > .now
            || selectedCertificateIsRevoked
    }

    private var compactProgressSubtitle: String {
        guard isSigning else {
            let size = signingArchiveSizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "IPA size pending"
            let eta = preflightEstimatedDuration.map { " · ETA \($0)" } ?? " · Ready to sign"
            return "v\(app.version) · \(size)\(eta)"
        }
        let percent = Int((min(max(signingProgressFraction, 0), 1) * 100).rounded())
        let elapsed = Date.now.timeIntervalSince(signingStartedAt)
        let remaining = signingProgressFraction > 0.05
            ? max(1, Int((elapsed * (1 - signingProgressFraction) / signingProgressFraction).rounded()))
            : 0
        let eta = remaining > 0 ? "~\(remaining)s left" : "estimating…"
        return "\(signingProgressStage) · \(percent.formatted())% · \(eta)"
    }

    private var compactSigningView: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                AppIconProgressRing(
                    iconData: signingArchiveIconData,
                    fallbackTitle: app.name,
                    accent: SigningIconAccent.color(from: signingArchiveIconData),
                    progress: isSigning ? signingProgressFraction : nil,
                    size: 58
                )
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name).font(.headline.weight(.bold)).lineLimit(1)
                        Spacer(minLength: 0)
                        if container.signingTasks.count > 1 {
                            Text("1 of \(container.signingTasks.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(compactProgressSubtitle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }
            SigningQuickPresetBar(isSigning: isSigning, apply: applyQuickPreset)
            SigningGlassActionBar(
                isSigning: isSigning,
                isPreflighting: isPreflighting,
                canSign: hasSelectedIdentity && !isLoadingSigningContext && !isLoadingExtensionIdentifiers
                    && !hasUnauthorizedManualAppGroup
                    && !(diskSpaceStatusMessage?.hasPrefix("Not enough") ?? false)
                    && !(method == .appleID && (appleIDCooldownUntil ?? .distantPast) > .now),
                installAfterSigning: installAfterSigning,
                startedAt: signingStartedAt,
                logger: container.diagnostics,
                onInstallChange: { installAfterSigning = $0 },
                onSign: { startSigning(installAfterSign: installAfterSigning) },
                onCancel: cancelSigning
            )
            .padding(.horizontal, -12)
            HStack(spacing: 10) {
                Button("Customize Signing", systemImage: "slider.horizontal.3") {
                    selectedSigningDetent = .large
                }
                .disabled(isSigning || isPreflighting)
                Button("Customize Sheet", systemImage: "rectangle.3.group") {
                    showingCustomizeSheet = true
                }
            }
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            SigningSmokedGlassSurface(accent: SigningIconAccent.color(from: signingArchiveIconData))
                .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
    }

    @MainActor
    private func trackCompactProgress() async {
        guard isSigning else { signingProgressFraction = 0; return }
        let stream = await container.diagnostics.stream(replayExisting: true)
        for await event in stream {
            guard !Task.isCancelled else { break }
            guard event.timestamp >= signingStartedAt, event.domain == .library,
                  event.operation == "signing" else { continue }
            let stage = event.stage
            let progress: Double
            if stage.hasPrefix("archive-validation") || stage.hasPrefix("pre-flight-validation") {
                progress = 0.15; signingProgressStage = "Preparing IPA"
            } else if stage.hasPrefix("bundle-patch") {
                progress = 0.35; signingProgressStage = "Processing"
            } else if stage.hasPrefix("extension-signing") {
                progress = 0.58; signingProgressStage = "Signing"
            } else if stage.hasPrefix("code-signature") {
                progress = 0.76; signingProgressStage = "Signing"
            } else if stage.hasPrefix("archive-repack") {
                progress = 0.9; signingProgressStage = "Completing"
            } else if stage.hasSuffix(".completed") {
                progress = 1; signingProgressStage = "Finishing"
            } else {
                continue
            }
            signingProgressFraction = max(signingProgressFraction, progress)
        }
    }

    @MainActor
    private func loadDeferredSigningState() async {
        SigningSheetPresentationTrace.record("deferred-start", appID: app.id)
        defer {
            isLoadingSigningContext = false
            SigningSheetPresentationTrace.record("deferred-end", appID: app.id)
            SigningSheetPresentationTrace.clear(appID: app.id)
        }
        await Task.yield()
        guard !Task.isCancelled else { return }

        let archiveReferences = SigningArchiveReferences(
            archiveURL: app.archiveURL,
            originalArchiveURL: app.originalArchiveURL,
            archiveRelativePath: app.archiveRelativePath,
            originalArchiveRelativePath: app.originalArchiveRelativePath
        )
        SigningSheetPresentationTrace.record("archive-metadata-start", appID: app.id)
        let archiveTask = Task.detached(priority: .userInitiated) {
            archiveReferences.loadPresentation()
        }
        let presentation = await withTaskCancellationHandler {
            await configureSigningForm()
            return await archiveTask.value
        } onCancel: {
            archiveTask.cancel()
        }
        SigningSheetPresentationTrace.record("archive-metadata-end", appID: app.id)
        guard !Task.isCancelled else { return }
        resolvedSigningArchiveURL = presentation.archiveURL
        signingArchiveSizeBytes = presentation.sizeBytes
        diskSpaceStatusMessage = presentation.diskSpaceMessage

        isLoadingExtensionIdentifiers = true
        profileLoaderTask = Task { await loadAuthorizedAppGroups() }
        extensionLoaderTask = Task { await loadExtensionIdentifiers() }
        identityHealthTask = Task { await refreshSigningIdentityHealth() }
        await profileLoaderTask?.value
        await extensionLoaderTask?.value
        await refreshInstallRouteState()

        guard !Task.isCancelled else { return }
        isLoadingSigningContext = false
        if startsWithInstall {
            installAfterSigning = true
            startSigning(installAfterSign: true)
        }
    }

    @MainActor
    private func restartIdentityDependentLoads() {
        guard !isRestoringSigningDraft else { return }
        profileLoaderTask?.cancel()
        identityHealthTask?.cancel()
        profileLoaderTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            await loadAuthorizedAppGroups()
        }
        identityHealthTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            await refreshSigningIdentityHealth()
        }
    }

    @MainActor
    private func cancelSheetWork() {
        preflightTask?.cancel()
        preflightTask = nil
        profileLoaderTask?.cancel()
        profileLoaderTask = nil
        extensionLoaderTask?.cancel()
        extensionLoaderTask = nil
        identityHealthTask?.cancel()
        identityHealthTask = nil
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
            .task(id: app.id) {
                await loadDeferredSigningState()
            }
            .onAppear {
                SigningSheetPresentationTrace.record("onAppear", appID: app.id)
                if dynamicTypeSize.isAccessibilitySize || shouldAutoExpandSigningSheet {
                    selectedSigningDetent = .large
                }
            }
            .onChange(of: shouldAutoExpandSigningSheet) { _, shouldExpand in
                if shouldExpand { selectedSigningDetent = .large }
            }
            .onChange(of: dynamicTypeSize) { _, size in
                if size.isAccessibilitySize { selectedSigningDetent = .large }
            }
            .task(id: isSigning) { await trackCompactProgress() }
            .onDisappear(perform: cancelSheetWork)
    }

    @ViewBuilder
    private var signingTaskView: some View {
        signingIdentityChangesView
    }

    @ViewBuilder
    private var signingIdentityChangesView: some View {
        signingNavigationStack
            .onChange(of: selectedCertificateID) { oldID, id in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldID != id else { return }
                if let id {
                    let identity = "certificate:\(id.uuidString)"
                    activeVaultIdentityID = identity
                    UserDefaults.standard.set(
                        identity,
                        forKey: "signingIdentityForBundle.\(app.bundleIdentifier.lowercased())"
                    )
                }
                restartIdentityDependentLoads()
            }
            .onChange(of: selectedAppleIDAccountID) { oldID, id in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldID != id else { return }
                if let id {
                    let identity = "apple-id:\(id.uuidString)"
                    activeVaultIdentityID = identity
                    UserDefaults.standard.set(
                        identity,
                        forKey: "signingIdentityForBundle.\(app.bundleIdentifier.lowercased())"
                    )
                }
                restartIdentityDependentLoads()
            }
            .onChange(of: method) { oldValue, newValue in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldValue != newValue else { return }
                restartIdentityDependentLoads()
            }
            .onChange(of: preferredSigningEngine) { oldValue, newValue in
                guard !isRestoringSigningDraft, !isLoadingSigningContext,
                      SigningEngineMode(persistedValue: oldValue) != SigningEngineMode(persistedValue: newValue) else { return }
                applyPreferredSigningEngine()
            }
            .onChange(of: autoFallbackEnabled) { oldValue, newValue in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldValue != newValue else { return }
                applyPreferredSigningEngine()
            }
            .onChange(of: customBundleID) { oldValue, newValue in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldValue != newValue else { return }
                preflightReport = nil
            }
            .onChange(of: enablePPQProtection) { oldValue, newValue in
                guard !isRestoringSigningDraft, !isLoadingSigningContext, oldValue != newValue else { return }
                preflightReport = nil
            }
            .onChange(of: isSigning) { _, active in
                UIAccessibility.post(notification: .announcement, argument: active ? "Signing started" : "Signing finished")
            }
            .onChange(of: errorMessage) { _, message in
                if let message { UIAccessibility.post(notification: .announcement, argument: message) }
            }
            .onChange(of: signingDraftData) { _, _ in persistSigningDraft() }
            .onChange(of: selectedIconPickerItem) { _, item in
                guard let item else { return }
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    customIconPNGData = image.pngData()
                }
            }
    }

    @ViewBuilder
    private var signingNavigationStack: some View {
        NavigationStack {
            Group {
                if selectedSigningDetent == .height(250) && !dynamicTypeSize.isAccessibilitySize {
                    compactSigningView
                } else {
                    signingForm
                }
            }
                .navigationTitle("Sign \(app.name)")
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showingDiagnosticLog) {
                    ActivityLogsView(logger: container.diagnostics, initialEventID: diagnosticEventID) {
                        showingDiagnosticLog = false
                    }
                }
                .toolbar { signingToolbarItems }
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
                .confirmationDialog("Reset signing options?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
                    Button("Reset to Original IPA", role: .destructive) { resetSigningOptions() }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Custom name, bundle ID, version, clone, entitlements, and profile choices will be cleared.") }
                .confirmationDialog("Signing is active", isPresented: $showingDismissConfirmation, titleVisibility: .visible) {
                    Button("Cancel Signing and Close", role: .destructive) { cancelSigning(); dismiss() }
                    Button("Keep Signing", role: .cancel) {}
                } message: { Text("The current job will be asked to cancel and its temporary profile staging will be cleaned up.") }
                .toolbar(selectedSigningDetent == .height(250) ? .hidden : .visible, for: .navigationBar)
                .presentationDetents([.height(250), .large], selection: $selectedSigningDetent)
                .presentationDragIndicator(.visible)
                .presentationBackground {
                    SigningSmokedGlassSurface(accent: SigningIconAccent.color(from: signingArchiveIconData))
                }
                .presentationCornerRadius(34)
        }
        .sheet(isPresented: $showingCustomizeSheet) {
            SigningSectionCustomizationSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
            .disabled(isSigning || isPreflighting || isLoadingSigningContext || isLoadingExtensionIdentifiers || !hasSelectedIdentity
                || hasUnauthorizedManualAppGroup
                || (method == .appleID && (appleIDCooldownUntil ?? .distantPast) > .now))
            .keyboardShortcut(.return, modifiers: [.command])
        }
    }

    @MainActor
    private func configureSigningForm() async {
        let wasRestoringDraft = isRestoringSigningDraft
        isRestoringSigningDraft = true
        defer { isRestoringSigningDraft = wasRestoringDraft }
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
        await selectSigningIdentityAutomatically(preferredID: preferredID)
        guard !Task.isCancelled else { return }
        let resolvedIdentityKey = method == .certificate
            ? selectedCertificateID.map { "certificate:\($0.uuidString)" }
            : selectedAppleIDAccountID.map { "apple-id:\($0.uuidString)" }
        hasIdentityChangedFromSignedArtifact = app.originKind == "signed"
            && signedArtifactIdentityKey.map { $0 != resolvedIdentityKey } == true
        lastSigningIdentityKey = resolvedIdentityKey
        selectedTweakIDs = Set(tweaks.filter(\.isEnabled).map(\.id))
        restoreSigningDraft()
        isRestoringSigningDraft = wasRestoringDraft
        applyPreferredSigningEngine()
        await adoptExplicitProfileAppIDAsDefault()
    }
}

private struct SigningArchivePresentation: Sendable {
    let archiveURL: URL?
    let sizeBytes: Int64?
    let diskSpaceMessage: String?
}

private struct SigningArchiveReferences: Sendable {
    let archiveURL: URL?
    let originalArchiveURL: URL?
    let archiveRelativePath: String?
    let originalArchiveRelativePath: String?

    func loadPresentation() -> SigningArchivePresentation {
        let resolvedOriginal = resolve(originalArchiveURL, relativePath: originalArchiveRelativePath)
        let resolvedCurrent = resolve(archiveURL, relativePath: archiveRelativePath)
        let resolved = resolvedOriginal ?? resolvedCurrent
        let sizeBytes = resolved.flatMap { url -> Int64? in
            guard let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            return Int64(fileSize)
        }
        let diskSpaceMessage = Self.diskSpaceMessage(for: sizeBytes)
        return SigningArchivePresentation(
            archiveURL: resolved,
            sizeBytes: sizeBytes,
            diskSpaceMessage: diskSpaceMessage
        )
    }

    private func resolve(_ storedURL: URL?, relativePath: String?) -> URL? {
        LibraryArchiveURLResolver.resolve(relativePath: relativePath)
            ?? LibraryArchiveURLResolver.resolve(storedURL)
    }

    private static func diskSpaceMessage(for size: Int64?) -> String? {
        guard let size, size > 0,
              let attributes = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
              let free = attributes[.systemFreeSize] as? NSNumber else { return nil }
        let required = Double(size) * 2.5
        let available = Double(free.int64Value)
        let availableText = ByteCountFormatter.string(fromByteCount: free.int64Value, countStyle: .file)
        guard available >= required else {
            let requiredBytes = required >= Double(Int64.max) ? Int64.max : Int64(required.rounded(.up))
            return "Not enough free space for a safe signing workspace (\(availableText) available; about "
                + "\(ByteCountFormatter.string(fromByteCount: requiredBytes, countStyle: .file)) recommended)."
        }
        return "Free space: \(availableText) · safe workspace estimate met."
    }
}
