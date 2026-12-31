//
//  SigningModeView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// Quick access to the same persisted signing-backend preference used by
/// the install pipeline and Settings.
struct SigningModeView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @State private var presetName = ""
    @State private var showingSavePreset = false
    @State private var showingIPAImporter = false
    @State private var showingBatchReview = false
    @State private var isPreparingBatch = false
    @State private var preparedBatchPackages: [BatchSigningPackage] = []
    @State private var batchPreparationNotice: String?
    @State private var showingBatchPreparationNotice = false
    @State private var showingClearHistoryConfirmation = false
    @State private var presetError: String?

    var body: some View {
        Form {
            modeSection
            failurePolicySection
            presetsSection
            batchSection
            historySection
            SigningLiveLogView()
            selectionSection
        }
        .fileImporter(
            isPresented: $showingIPAImporter,
            allowedContentTypes: packageFileTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                inspectBatchPackages(urls)
            case .failure(let error):
                downloadStore.reportSigningBatchIssue(
                    "The file picker could not open the selected packages: \(error.localizedDescription)")
            }
        }
        .sheet(isPresented: $showingBatchReview) {
            BatchSigningReviewView(
                packages: preparedBatchPackages,
                preparationWarnings: batchPreparationNotice?.components(separatedBy: "\n") ?? []
            )
            .kagiEnvironment()
        }
        .alert("Batch preparation", isPresented: $showingBatchPreparationNotice) {
            Button("OK", role: .cancel) { showingBatchPreparationNotice = false }
        } message: {
            Text(batchPreparationNotice ?? "No selected package could be prepared.")
        }
        .confirmationDialog(
            "Clear all signing history?",
            isPresented: $showingClearHistoryConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear history", role: .destructive) {
                downloadStore.clearSigningHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes saved signing metadata. It does not remove exported IPA files.")
        }
        .alert("Save signing preset", isPresented: $showingSavePreset) {
            TextField("Preset name", text: $presetName)
            Button("Save") {
                do {
                    try settingsStore.saveSigningPreset(named: presetName)
                    presetError = nil
                } catch {
                    presetError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Presets save the signer mode and pre-signing capability fallback policy.")
        }
        .alert(
            "Signing preset",
            isPresented: Binding(
                get: { presetError != nil },
                set: { if !$0 { presetError = nil } })
        ) {
            Button("OK", role: .cancel) { presetError = nil }
        } message: {
            Text(presetError ?? "")
        }
        .navigationTitle("Signing Mode")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sections

    // Each section is its own view: the whole form in one expression was
    // more than the type checker would take in reasonable time.

    @ViewBuilder
    private var modeSection: some View {
        Section {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                ForEach(SigningBackendSelection.allCases, id: \.self) { selection in
                    let isSelected = settingsStore.configuration.signingMode == selection
                    Button {
                        settingsStore.setSigningMode(selection)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .center, spacing: 6) {
                                Text(selection.displayName)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 2)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            Text(selection.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            if selection == .auto {
                                Text("RECOMMENDED · DEFAULT")
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .tracking(0.35)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemGroupedBackground))
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.18),
                                    lineWidth: isSelected ? 1.5 : 0.75)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        "\(selection.displayName). \(selection.summary). "
                            + (isSelected ? "Selected." : "Not selected.")
                    )
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("signing.backend.\(selection.rawValue)")
                    .frame(minHeight: 44)
                }
            }
        } header: {
            Text("Signing backend")
        } footer: {
            Text(
                "Auto is the default coordinator. It selects Core, Native or Standard from the package requirements and records the selected and executed backend. Core uses its own staged signing executor over KagiStore's shared archive, Mach-O, CMS, profile and verification primitives, with deterministic preflight and per-target profile reconciliation. Native and Standard remain separate execution modes. Fallback is allowed only after an explicit pre-execution capability rejection; authorization, signing and verification failures remain terminal."
            )
        }
    }

    @ViewBuilder
    private var failurePolicySection: some View {
        Section {
            Toggle(
                "Allow capability fallback before signing",
                isOn: Binding(
                    get: { settingsStore.configuration.allowSigningFallback },
                    set: { settingsStore.setSigningFallbackAllowed($0) }))
            Text(
                "This only resolves unsupported capability requests before signing begins. "
                    + "Authorization, execution, and verification failures are terminal."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("Failure policy")
        }
    }

    @ViewBuilder
    private var presetsSection: some View {
        Section {
            Button {
                presetName = ""
                showingSavePreset = true
            } label: {
                Label("Save current mode as preset", systemImage: "plus")
            }
            ForEach(settingsStore.configuration.signingPresets) { preset in
                HStack {
                    Button {
                        do {
                            try settingsStore.applySigningPreset(preset.id)
                            presetError = nil
                        } catch {
                            presetError = error.localizedDescription
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preset.name)
                                .foregroundStyle(.primary)
                            Text(
                                preset.isApplicable
                                    ? "\(preset.selection.displayName) · capability fallback \(preset.allowFallback ? "on" : "off")"
                                    : "Unavailable or verification policy is invalid"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(!preset.isApplicable)
                    Spacer(minLength: 4)
                    Menu {
                        Button("Delete preset", role: .destructive) {
                            do {
                                try settingsStore.deleteSigningPreset(preset.id)
                                presetError = nil
                            } catch {
                                presetError = error.localizedDescription
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Preset actions")
                }
            }
            if settingsStore.configuration.signingPresets.isEmpty {
                Text(
                    "Presets store backend selection and pre-signing capability fallback policy. Runtime failures remain terminal; signature and profile verification are mandatory."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        } header: {
            Text("Saved presets")
        }
    }

    @ViewBuilder
    private var batchSection: some View {
        Section {
            Button {
                showingIPAImporter = true
            } label: {
                Label("Choose IPA files to review and sign", systemImage: "doc.badge.plus")
            }
            .disabled(isPreparingBatch)
            if isPreparingBatch {
                ProgressView("Inspecting selected packages…")
            }
            if let batchPreparationNotice {
                Text(batchPreparationNotice)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            NavigationLink("Review batch package options") {
                PackageOptionsSheet()
            }
            if let notice = downloadStore.signingBatchNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(downloadStore.signingBatchSummaries) { batch in
                VStack(alignment: .leading, spacing: 4) {
                    Text(batch.statusText)
                        .font(.subheadline.weight(.medium))
                    Text("\(batch.failed) failed · \(batch.cancelled) cancelled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if batch.failed > 0 {
                        Button("Retry failed packages only") {
                            downloadStore.retryFailedSigningBatch(batch.id)
                        }
                        .font(.caption)
                    }
                }
            }
            ForEach(downloadStore.items.filter { $0.signingBatchID != nil }.suffix(40)) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .lineLimit(1)
                        Text(batchItemStatus(item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let progress = item.installProgress, item.state.isActive {
                            ProgressView(value: progress.fraction)
                            Text("\(Int(progress.fraction * 100))% · \(progress.detail ?? progress.stage.displayName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    if item.state.isActive {
                        Button(role: .destructive) {
                            downloadStore.cancel(id: item.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .accessibilityLabel("Cancel signing job")
                    } else if item.canRetry {
                        Button("Retry") { downloadStore.retry(id: item.id) }
                    }
                }
            }
        } header: {
            Text("Batch signing queue")
        } footer: {
            Text(
                "Packages are signed serially through the existing Standard/Native selector and exported individually. One failure does not stop the remaining queue. A partial batch is never labeled successful."
            )
        }
    }

    @ViewBuilder
    private var historySection: some View {
        Section {
            if let notice = downloadStore.signingHistoryNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(downloadStore.signingHistory.prefix(40)) { record in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.displayName ?? record.packageName)
                            .font(.subheadline.weight(.medium))
                        Text(historySubtitle(record))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let failure = record.failureReason {
                            Text(failure)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        if let recovery = record.recoverySuggestion {
                            Text(recovery)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let backendNote = record.backendNote {
                            Text(backendNote)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        DisclosureGroup("Inspect signing report") {
                            LabeledContent("Outcome", value: record.outcome.rawValue.capitalized)
                            LabeledContent("Selected backend", value: record.backendName ?? "Not recorded")
                            LabeledContent("Executed backend", value: record.executedBackendName ?? "Not recorded")
                            LabeledContent("Signing identity", value: record.certificateName ?? "Not recorded")
                            if let fingerprint = record.certificateFingerprint {
                                LabeledContent("Certificate SHA-256", value: fingerprint)
                                    .textSelection(.enabled)
                            }
                            LabeledContent("Main profile UUID", value: record.profileUUID ?? "Not recorded")
                            if let assignments = record.profileAssignments, !assignments.isEmpty {
                                Text("Main and nested app profile assignments")
                                    .font(.caption.weight(.semibold))
                                ForEach(assignments) { assignment in
                                    LabeledContent {
                                        Text(assignment.profileUUID)
                                    } label: {
                                        Text(assignment.bundleIdentifier)
                                    }
                                    .font(.caption)
                                }
                            }
                            if let inventory = record.appBundleInventory, !inventory.isEmpty {
                                LabeledContent("App bundle inventory", value: inventory.joined(separator: ", "))
                            }
                            if let count = record.signedImageCount {
                                LabeledContent("Signed Mach-O images", value: "\(count)")
                            }
                            if let digest = record.inputPackageSHA256 {
                                LabeledContent("Input package SHA-256", value: digest)
                                    .textSelection(.enabled)
                            }
                            if let digest = record.deliveryArtifactSHA256 {
                                LabeledContent("Output artifact SHA-256", value: digest)
                                    .textSelection(.enabled)
                            }
                            LabeledContent("CodeDirectory page verification", value: verificationLabel(record.codeDirectoryVerification))
                            LabeledContent("CMS signature verification", value: verificationLabel(record.cmsVerification))
                            LabeledContent("CodeResources seal verification", value: verificationLabel(record.resourceSealVerification))
                            LabeledContent(
                                "Entitlement authorization", value: verificationLabel(record.entitlementAuthorizationVerification))
                            if let keys = record.requestedEntitlementKeys, !keys.isEmpty {
                                LabeledContent("Requested entitlement keys", value: keys.joined(separator: ", "))
                            }
                            if let stage = record.failureStage {
                                LabeledContent("Failure stage", value: stage)
                            }
                            if let failure = record.failureReason {
                                LabeledContent("Failure detail", value: failure)
                            }
                            if let recovery = record.recoverySuggestion {
                                LabeledContent("Recovery", value: recovery)
                            }
                            if record.stagedArtifactRecovery == .retainedForRecovery {
                                Text(
                                    "A staged artifact was retained after cleanup failed. Its path is intentionally not persisted in history; inspect the live failure notice before closing it."
                                )
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                            }
                            if let warnings = record.backendNote {
                                LabeledContent("Warnings / backend details", value: warnings)
                            }
                            if let delivery = record.deliveryStatus {
                                LabeledContent("Delivery status", value: delivery.displayName)
                            }
                        }
                        .font(.caption)
                    }
                    Spacer(minLength: 4)
                    Button(role: .destructive) {
                        downloadStore.deleteSigningHistoryRecord(record.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Delete signing history entry")
                }
            }
            if !downloadStore.signingHistory.isEmpty
                || downloadStore.signingHistoryNotice != nil
            {
                Button("Clear signing history", role: .destructive) {
                    showingClearHistoryConfirmation = true
                }
            }
        } header: {
            Text("Signing history")
        } footer: {
            Text("History contains public metadata only; private keys, passwords, P12 files, and profile contents are never saved here.")
        }
    }

    @ViewBuilder
    private var selectionSection: some View {
        Section {
            Label(
                settingsStore.configuration.signingMode.displayName,
                systemImage: "signature")
            Text(
                "The selected mode is shared with install signing. Presets are stored in app configuration; signing credentials are never included."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        } header: {
            Text("Current selection")
        }
    }

    private func inspectBatchPackages(_ urls: [URL]) {
        guard !isPreparingBatch else { return }
        guard !urls.isEmpty, urls.count <= BatchSigningPlanValidation.maximumPackages else {
            downloadStore.reportSigningBatchIssue(
                urls.isEmpty
                    ? "Select at least one IPA or TIPA package."
                    : "A signing batch can contain at most 30 packages.")
            return
        }
        isPreparingBatch = true
        batchPreparationNotice = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                () -> ([BatchSigningPackage], [String]) in
                var packages: [BatchSigningPackage] = []
                var warnings: [String] = []
                let inspector = IPAInspectionService()
                for url in urls {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let values = try url.resourceValues(forKeys: [
                            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                        ])
                        guard values.isRegularFile == true, values.isSymbolicLink != true,
                            let size = values.fileSize, size > 0,
                            size <= 2 * 1_073_741_824,
                            ["ipa", "tipa"].contains(url.pathExtension.lowercased())
                        else {
                            throw StoreError.preconditionFailed(
                                "Choose a regular IPA or TIPA package no larger than 2 GiB.")
                        }
                        let report = try inspector.inspect(url)
                        guard report.unsafeArchivePaths.isEmpty,
                            report.duplicateArchivePaths.isEmpty
                        else {
                            throw StoreError.preconditionFailed(
                                "The archive contains unsafe or duplicate paths and "
                                    + "was excluded from this batch.")
                        }
                        if !report.structuralFindings.isEmpty {
                            throw StoreError.preconditionFailed(
                                report.structuralFindings.map(\.message).joined(separator: " · "))
                        }
                        packages.append(
                            BatchSigningReviewPreparation.makePackage(
                                sourceURL: url, report: report))
                    } catch {
                        warnings.append(
                            "\(url.lastPathComponent) was not prepared: "
                                + error.localizedDescription)
                    }
                }
                return (packages, warnings)
            }.value
            preparedBatchPackages = result.0
            batchPreparationNotice = result.1.isEmpty ? nil : result.1.joined(separator: "\n")
            isPreparingBatch = false
            if preparedBatchPackages.isEmpty {
                showingBatchPreparationNotice = true
            } else {
                showingBatchReview = true
            }
        }
    }

    private var packageFileTypes: [UTType] {
        let types = ["ipa", "tipa"].compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types
    }

    private func batchItemStatus(_ item: DownloadStore.Item) -> String {
        switch item.state {
        case .queued: return "Pending"
        case .running:
            let stage = item.installProgress?.stage.displayName ?? "Signing"
            let detail = item.installProgress?.detail
            return "Processing · \(stage)" + (detail.map { " · \($0)" } ?? "")
        case .paused: return "Processing · paused"
        case .verifying: return "Processing · verifying signed package"
        case .finished: return "Succeeded · signed and exported"
        case .failed(let message): return "Failed · \(message)"
        case .cancelled: return "Cancelled"
        }
    }

    private func verificationLabel(_ status: SigningHistoryRecord.VerificationStatus?) -> String {
        switch status {
        case .verified: "Verified before success was reported"
        case .failed: "Failed"
        case .notCompleted: "Not completed"
        case nil: "Not recorded"
        }
    }

    private func historySubtitle(_ record: SigningHistoryRecord) -> String {
        let signing = "Signing \(record.outcome.rawValue)"
        let delivery = record.deliveryStatus.map { " · \($0.displayName)" } ?? ""
        let channel = record.deliveryChannel.map { " via \($0.uppercased())" } ?? ""
        let backend: String
        if let selected = record.backendName,
            let executed = record.executedBackendName,
            selected != executed
        {
            backend = " · \(selected) (\(executed) executed)"
        } else {
            backend = record.backendName.map { " · \($0)" } ?? ""
        }
        let bundle = record.bundleIdentifier.map { " · \($0)" } ?? ""
        let version = record.version.map { " (\($0))" } ?? ""
        let date = record.signedAt.formatted(date: .abbreviated, time: .shortened)
        return "\(signing)\(delivery)\(channel)\(backend)\(bundle)\(version) · \(date)"
    }
}
