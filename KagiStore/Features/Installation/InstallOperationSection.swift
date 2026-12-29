//
//  InstallOperationSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// What each installation operation is doing, what it has proven, and what the
/// next action is.
///
/// The rows are the queue's own record (`InstallOperation`), copied into the
/// download store's items; nothing here computes a stage or an obstacle of its
/// own. A row can therefore never claim more than the queue recorded — in
/// particular, nothing short of a device report is shown as installed.
struct InstallOperationSection: View {
    @EnvironmentObject private var downloadStore: DownloadStore

    private var operations: [DownloadStore.Item] {
        downloadStore.items
            .filter { $0.isInstall && $0.installOperation != nil }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        Section {
            if operations.isEmpty {
                Text(
                    "No installation has run yet. When one starts, its stage, route, "
                        + "failure cause and next action appear here."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                ForEach(operations.prefix(4)) { item in
                    row(item)
                }
            }
        } header: {
            Text("Installation operations")
        } footer: {
            Text(
                "A download, a signature, an export or a handoff is progress, not "
                    + "installation. Only a report from the device itself changes the last "
                    + "line of an operation."
            )
            .font(.caption)
        }
    }

    private func row(_ item: DownloadStore.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let operation = item.installOperation {
                    Label(
                        operation.state.title,
                        systemImage: symbol(for: operation.state)
                    )
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(tone(for: operation.state))
                }
            }

            if let operation = item.installOperation {
                if operation.state.isInFlight, let progress = item.installProgress {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                }
                LabeledContent("Route", value: operation.route ?? "Not recorded")
                LabeledContent("Evidence", value: operation.report.detail)
                if let version = operation.deviceReportedVersion {
                    LabeledContent("Device reported", value: version)
                }
                if let obstacle = operation.obstacle {
                    Text(obstacle.title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.warning)
                    Text(obstacle.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let recovery = operation.recovery {
                    Text(recovery.action.title)
                        .font(.caption.weight(.medium))
                    ForEach(recovery.steps.prefix(3), id: \.self) { step in
                        Text(step)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(
                        recovery.retryEligible
                            ? "A retry is available. " + recovery.retryNote
                            : "No retry is offered. " + recovery.retryNote
                    )
                    .font(.caption2)
                    .foregroundStyle(recovery.retryEligible ? Theme.success : .secondary)
                }
                if !operation.history.isEmpty {
                    DisclosureGroup("History") {
                        ForEach(Array(operation.history.enumerated()), id: \.offset) { _, event in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(event.state.title)
                                    .font(.caption2)
                                Spacer(minLength: 4)
                                Text(Theme.shortDate(event.at))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let detail = event.detail {
                                Text(detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func symbol(for state: InstallOperationState) -> String {
        switch state {
        case .queued: return "clock"
        case .preparing: return "shippingbox"
        case .authenticating: return "person.badge.key"
        case .signing: return "signature"
        case .verifyingPackage: return "checkmark.seal"
        case .prepared: return "doc.badge.arrow.up"
        case .handingOff: return "arrow.up.forward.square"
        case .handedOff: return "arrow.up.forward.circle"
        case .awaitingDeviceEvidence: return "questionmark.circle"
        case .deviceReported: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle"
        case .cancelled: return "xmark.circle"
        }
    }

    private func tone(for state: InstallOperationState) -> Color {
        switch state {
        case .deviceReported: return Theme.success
        case .failed: return Theme.danger
        case .cancelled: return .secondary
        case .awaitingDeviceEvidence, .handedOff, .prepared: return Theme.warning
        default: return .secondary
        }
    }
}
