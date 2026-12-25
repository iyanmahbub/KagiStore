//
//  DurableExtractionSessionsSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Shared recovery and cleanup surface for durable IPA/ZIP extraction jobs.
struct DurableExtractionSessionsSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    var finishZIPImportsInLibrary = false
    @State private var failureMessage: String?

    var body: some View {
        Group {
            if !environment.durableExtractionSessions.isEmpty
                || !environment.archivePreparationProgress.isEmpty
            {
                if !environment.archivePreparationProgress.isEmpty {
                    Section("Preparing archives") {
                        ForEach(environment.archivePreparationProgress) { progress in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(progress.sourceName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                if let fraction = progress.fractionCompleted {
                                    ProgressView(value: fraction)
                                    let copied = ByteCountFormatter.string(
                                        fromByteCount: progress.copiedBytes, countStyle: .file)
                                    let total = ByteCountFormatter.string(
                                        fromByteCount: progress.totalBytes, countStyle: .file)
                                    Text("Copying source archive · \(copied) of \(total)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ProgressView()
                                    Text("Preparing a private source copy…")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("archive-preparation-\(progress.id.uuidString)")
                        }
                    }
                }
                if !environment.durableExtractionSessions.isEmpty {
                    Section("Saved archive extractions") {
                        ForEach(environment.durableExtractionSessions) { session in
                            sessionRow(session)
                        }
                    }
                }
            }
        }
        .task { environment.refreshDurableExtractionSessions() }
        .alert("Extraction", isPresented: Binding(
            get: { failureMessage != nil },
            set: { if !$0 { failureMessage = nil } })) {
                Button("OK", role: .cancel) { failureMessage = nil }
            } message: {
                Text(failureMessage ?? "")
            }
    }

    @ViewBuilder
    private func sessionRow(_ session: DurableArchiveExtractionStore.Session) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.sourceName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text(stateLabel(session, isActive: environment.activeDurableExtractionIDs.contains(session.id)))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(stateColor(session.state))
            }
            if session.totalMembers > 0 {
                ProgressView(value: session.progress)
                Text("\(session.completedMembers) of \(session.totalMembers) files verified")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let digest = session.archiveSHA256 {
                Text("Source SHA-256 · \(digest.prefix(16))…")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
            if let message = session.message, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            actionRow(session)
            if session.state == .completed {
                Text("The verified extraction is kept in a private workspace. It is not a signed IPA and has not been installed.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityIdentifier("durable-extraction-\(session.id.uuidString)")
    }

    @ViewBuilder
    private func actionRow(_ session: DurableArchiveExtractionStore.Session) -> some View {
        let isActive = environment.activeDurableExtractionIDs.contains(session.id)
        if isActive {
            HStack {
                if session.state == .paused {
                    Button("Resume") { resume(session.id) }
                } else {
                    Button("Pause") { environment.pauseDurableArchiveExtraction(session.id) }
                }
                Button("Cancel and discard", role: .destructive) {
                    environment.cancelDurableArchiveExtraction(session.id)
                }
            }
            .buttonStyle(.borderless)
        } else {
            HStack {
                if session.state == .prepared || session.state == .paused || session.state == .interrupted {
                    Button("Resume extraction") { resume(session.id) }
                        .buttonStyle(.borderless)
                }
                if finishZIPImportsInLibrary,
                    session.sourceName.lowercased().hasSuffix(".zip"),
                    session.state == .completed
                        || session.state == .interrupted
                        || session.state == .paused
                        || session.state == .prepared
                {
                    Button(session.state == .completed ? "Finish Library import" : "Resume and finish Library import") {
                        Task {
                            await environment.resumeLibraryArchiveImport(session.id)
                            environment.refreshDurableExtractionSessions()
                        }
                    }
                    .buttonStyle(.borderless)
                }
                Button("Discard", role: .destructive) {
                    environment.discardDurableArchiveExtraction(session.id)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func resume(_ id: UUID) {
        Task {
            do {
                _ = try await environment.resumeDurableArchiveExtraction(id)
            } catch {
                failureMessage = error.localizedDescription
            }
        }
    }

    private func stateLabel(
        _ session: DurableArchiveExtractionStore.Session,
        isActive: Bool
    ) -> String {
        if isActive && session.state == .extracting { return "Extracting" }
        switch session.state {
        case .prepared: return "Ready"
        case .extracting: return "Interrupted"
        case .paused: return "Paused"
        case .interrupted: return "Interrupted · resume available"
        case .readyToCommit: return "Finishing validation"
        case .completed: return "Complete · verified"
        case .failed: return "Failed"
        case .corrupted: return "Checkpoint invalid"
        }
    }

    private func stateColor(_ state: DurableArchiveExtractionStore.State) -> Color {
        switch state {
        case .completed: return Theme.success
        case .failed, .corrupted: return Theme.danger
        case .paused, .interrupted, .readyToCommit: return Theme.warning
        case .prepared, .extracting: return .secondary
        }
    }
}
