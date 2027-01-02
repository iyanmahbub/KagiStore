//
//  SignerHandoffSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// The import-to-handoff workflow for a user who already has a signing app: measure the
/// package, hand it out through the share sheet or Files, take the signed file back, and
/// re-validate it before iOS is allowed near it.
///
/// Nothing here detects a signer. KagiStore cannot see other apps, will not guess at their
/// URL schemes, and never claims a package is installed: it reports what it measured and what
/// the user told it, and the last step is the user's own glance at the Home Screen.
struct SignerHandoffSection: View {
    @EnvironmentObject private var handoff: SignerHandoffStore

    @State private var isChoosingPackage = false
    @State private var isChoosingReturned = false
    @State private var isSharing = false

    /// Both containers are offered: a `.tipa` is the same archive, and a picker
    /// that greys it out reads as a broken import.
    private var packageTypes: [UTType] { PackageFileTypes.all }

    var body: some View {
        Section {
            if let record = handoff.current {
                stageTimeline(for: record)
                if let notice = handoff.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions(for: record)
                if let guidance = record.expiryGuidance() {
                    Text(guidance)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = handoff.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(
                    "Have a signing app already? Import a package, hand it over, and bring the "
                        + "signed file back. KagiStore measures both files itself."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Button {
                    isChoosingPackage = true
                } label: {
                    Label("Import a package for your signer", systemImage: "square.and.arrow.down")
                }
            }
            if handoff.isWorking {
                ProgressView().controlSize(.small)
            }
        } header: {
            Text("Hand off to your signer")
        } footer: {
            Text(
                "KagiStore does not detect signing apps and does not open their URL schemes. iOS "
                    + "decides whether a package installs; KagiStore never reports a package as installed.")
        }
        .fileImporter(
            isPresented: $isChoosingPackage,
            allowedContentTypes: packageTypes + [.archive],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result, returning: false)
        }
        .fileImporter(
            isPresented: $isChoosingReturned,
            allowedContentTypes: packageTypes + [.archive],
            allowsMultipleSelection: false
        ) { result in
            handlePick(result, returning: true)
        }
        .sheet(isPresented: $isSharing) {
            if let url = handoff.packageURL {
                ShareSheet(items: [url])
            }
        }
    }

    // MARK: - Pieces

    private func stageTimeline(for record: SignerHandoffRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(handoffStages, id: \.self) { stage in
                HStack(spacing: 6) {
                    Image(systemName: symbol(for: stage, current: record.stage))
                        .foregroundStyle(tone(for: stage, current: record.stage))
                    Text(stage.title)
                        .font(.caption)
                        .foregroundStyle(stage == record.stage ? .primary : .secondary)
                }
            }
            Text("\(record.displayName) · \(record.bundleIdentifier) · \(record.version) (\(record.build))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func actions(for record: SignerHandoffRecord) -> some View {
        switch record.stage {
        case .awaitingSigner, .failed:
            Button {
                isSharing = true
                // Recorded when the sheet is dismissed, not when it opens: opening a sheet is
                // not evidence that anything was handed over.
            } label: {
                Label(SignerHandoffMethod.shareSheet.title, systemImage: "square.and.arrow.up")
            }
            .onChange(of: isSharing) { _, isPresented in
                if !isPresented { handoff.markSent(.shareSheet) }
            }
            Button {
                handoff.markSent(.saveToFiles)
            } label: {
                Label(SignerHandoffMethod.saveToFiles.title, systemImage: "folder")
            }
            if record.stage == .failed {
                Button {
                    handoff.retry()
                } label: {
                    Label("Try again", systemImage: "arrow.counterclockwise")
                }
            }
        case .sentToSigner:
            Button {
                isChoosingReturned = true
            } label: {
                Label(
                    SignerHandoffMethod.documentPickerReturn.title,
                    systemImage: "tray.and.arrow.down")
            }
            Button("Cancel handoff", role: .destructive) { handoff.cancel() }
        case .readyForHandoff:
            Button {
                handoff.markHandedOff()
            } label: {
                Label("Mark handed to iOS", systemImage: "checkmark.circle")
            }
            Text(
                "Install the package from the signer, or from the returned file, then check your "
                    + "Home Screen. KagiStore cannot confirm the result."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Button("Cancel handoff", role: .destructive) { handoff.cancel() }
        case .imported, .inspected, .signedReturned, .handoffCompleted, .outcomeUnknown,
            .cancelled:
            Button("Start again", role: .destructive) { handoff.reset() }
        }
    }

    private var handoffStages: [SignerHandoffStage] {
        [
            .imported, .inspected, .awaitingSigner, .sentToSigner, .signedReturned,
            .readyForHandoff, .handoffCompleted, .outcomeUnknown,
        ]
    }

    private func symbol(for stage: SignerHandoffStage, current: SignerHandoffStage) -> String {
        if stage == current { return "largecircle.fill.circle" }
        if stage.isTerminal { return "circle" }
        return "circle"
    }

    private func tone(for stage: SignerHandoffStage, current: SignerHandoffStage) -> Color {
        stage == current ? .accentColor : .secondary
    }

    private func handlePick(
        _ result: Result<[URL], Error>,
        returning: Bool
    ) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            Task {
                if returning {
                    await handoff.receiveReturned(url: url)
                } else {
                    await handoff.prepare(url: url)
                }
            }
        case let .failure(error):
            handoff.errorMessage = error.localizedDescription
        }
    }
}
