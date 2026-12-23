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
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @State private var presetName = ""
    @State private var showingSavePreset = false
    @State private var showingIPAImporter = false
    @State private var showingClearHistoryConfirmation = false
    @State private var presetError: String?

    var body: some View {
        Form {
            Section {
                Picker(
                    "Mode",
                    selection: Binding(
                        get: { settingsStore.configuration.signingMode },
                        set: { settingsStore.setSigningMode($0) })) {
                    ForEach(SigningBackendSelection.allCases, id: \.self) { selection in
                        Text(selection.displayName).tag(selection)
                    }
                }
                .pickerStyle(.inline)
            } header: {
                Text("Signing backend")
            } footer: {
                Text(
                    "Automatic selects a compatible backend. An explicit mode is tried first; when fallback is enabled, another compatible signer may be attempted after an unsupported request or signing failure. Disable fallback for fail-closed explicit selection."
                )
            }

            Section {
                Toggle(
                    "Allow compatible signer fallback",
                    isOn: Binding(
                        get: { settingsStore.configuration.allowSigningFallback },
                        set: { settingsStore.setSigningFallbackAllowed($0) }))
                Text(
                    "When enabled, another compatible signer may be tried after a selected backend fails. "
                        + "Every successful path still runs required staged verification.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Failure policy")
            }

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
                                        ? "\(preset.selection.displayName) · fallback \(preset.allowFallback ? "on" : "off")"
                                        : "Unavailable or verification policy is invalid")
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
                    Text("Presets store backend selection and fallback policy. Signature and profile verification remain mandatory.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Saved presets")
            }

            Section {
                Button {
                    showingIPAImporter = true
                } label: {
                    Label("Choose IPA files to sign", systemImage: "doc.badge.plus")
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
                Text("Packages are signed serially through the existing Standard/Native selector and exported individually. One failure does not stop the remaining queue. A partial batch is never labeled successful.")
            }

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
                            if let digest = record.deliveryArtifactSHA256 {
                                Text("Artifact SHA-256 · \(digest.prefix(12))…")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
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

            Section {
                Label(
                    settingsStore.configuration.signingMode.displayName,
                    systemImage: settingsStore.configuration.signingMode == .automatic
                        ? "wand.and.stars" : "signature")
                Text("The selected mode is shared with install signing. Presets are stored in app configuration; signing credentials are never included.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Current selection")
            }
        }
        .fileImporter(
            isPresented: $showingIPAImporter,
            allowedContentTypes: packageFileTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                Task {
                    await downloadStore.startBatchSigning(
                        from: urls,
                        preset: settingsStore.activeSigningPreset,
                        policy: settingsStore.effectiveSigningPolicy,
                        edits: packageOptionsStore.installEdits,
                        injections: packageOptionsStore.injections,
                        injectionOptions: packageOptionsStore.injectionOptions,
                        appGroups: packageOptionsStore.installAppGroups,
                        entitlementOverrides: packageOptionsStore.installEntitlementOverrides)
                }
            case .failure(let error):
                downloadStore.reportSigningBatchIssue(
                    "The file picker could not open the selected packages: \(error.localizedDescription)")
            }
        }
        .confirmationDialog(
            "Clear all signing history?",
            isPresented: $showingClearHistoryConfirmation,
            titleVisibility: .visible)
        {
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
            Text("Presets save only the current signer mode and fallback policy.")
        }
        .alert(
            "Signing preset",
            isPresented: Binding(
                get: { presetError != nil },
                set: { if !$0 { presetError = nil } }))
        {
            Button("OK", role: .cancel) { presetError = nil }
        } message: {
            Text(presetError ?? "")
        }
        .navigationTitle("Signing Mode")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var packageFileTypes: [UTType] {
        let types = ["ipa", "tipa"].compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types
    }

    private func batchItemStatus(_ item: DownloadStore.Item) -> String {
        switch item.state {
        case .queued: return "Queued"
        case .running: return item.installProgress?.stage.displayName ?? "Signing"
        case .paused: return "Paused"
        case .verifying: return "Verifying signed package"
        case .finished: return "Signed and exported"
        case .failed(let message): return message
        case .cancelled: return "Cancelled"
        }
    }

    private func historySubtitle(_ record: SigningHistoryRecord) -> String {
        let signing = "Signing \(record.outcome.rawValue)"
        let delivery = record.deliveryStatus.map { " · \($0.displayName)" } ?? ""
        let channel = record.deliveryChannel.map { " via \($0.uppercased())" } ?? ""
        let backend = record.backendName.map { " · \($0)" } ?? ""
        let bundle = record.bundleIdentifier.map { " · \($0)" } ?? ""
        let version = record.version.map { " (\($0))" } ?? ""
        let date = record.signedAt.formatted(date: .abbreviated, time: .shortened)
        return "\(signing)\(delivery)\(channel)\(backend)\(bundle)\(version) · \(date)"
    }
}
