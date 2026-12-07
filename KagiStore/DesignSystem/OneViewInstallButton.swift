// Copyright (c) KagiStore. All rights reserved.

import KagiStoreDomain
import Network
import SwiftUI

/// Primary install affordance shared by Discover, Library, and Updates.
///
/// One control covers the whole pipeline: queue the download, surface progress in place,
/// then hand off to the installed app. State is derived from ``ManagedDownload`` so every
/// screen renders the same stage without owning duplicate progress logic.
struct OneViewInstallButton: View {
    enum Stage: Equatable {
        case available
        case downloading(progress: Double?, detail: String)
        case completed
        case failed(String)
        case unavailable(String)

        init(download: ManagedDownload?) {
            guard let download else {
                self = .available
                return
            }
            switch download.status {
            case .queued:
                self = .downloading(progress: 0, detail: "Queued")
            case .downloading:
                self = .downloading(progress: download.progress, detail: download.statusLine)
            case .paused:
                self = .downloading(progress: download.progress, detail: "Paused")
            case .completed:
                self = .completed
            case .failed:
                self = .failed(download.errorMessage ?? "The download failed.")
            }
        }

        var title: String {
            switch self {
            case .available: "Install"
            case .downloading(_, let detail): detail
            case .completed: "Installed"
            case .failed: "Retry"
            case .unavailable: "Unavailable"
            }
        }

        var symbol: String {
            switch self {
            case .available: "arrow.down.circle.fill"
            case .downloading: "arrow.down.circle"
            case .completed: "checkmark.circle.fill"
            case .failed: "exclamationmark.circle"
            case .unavailable: "nosign"
            }
        }

        var isActionable: Bool {
            switch self {
            case .available, .failed: true
            case .downloading, .completed, .unavailable: false
            }
        }

        var tint: Color {
            switch self {
            case .available: .accentColor
            case .downloading: .blue
            case .completed: .green
            case .failed: .red
            case .unavailable: .secondary
            }
        }
    }

    let stage: Stage
    var install: () -> Void
    var cancel: () -> Void

    var body: some View {
        Group {
            switch stage {
            case .downloading(let progress, _):
                HStack(spacing: 8) {
                    if let progress {
                        ProgressView(value: progress)
                            .frame(maxWidth: 90)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(stage.title)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button(role: .cancel, action: cancel) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel download")
                }
            default:
                Button(action: install) {
                    Label(stage.title, systemImage: stage.symbol)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(stage.tint)
                .disabled(!stage.isActionable)
                .accessibilityHint(accessibilityHint)
            }
        }
    }

    private var accessibilityHint: String {
        switch stage {
        case .available: "Downloads and stages the archive for signing."
        case .completed: "The archive has finished downloading."
        case .failed(let message): message
        case .unavailable(let reason): reason
        case .downloading: "Transfer in progress."
        }
    }
}

/// Compact variant used inside list rows where vertical space is tight.
struct OneViewInstallCompactButton: View {
    let stage: OneViewInstallButton.Stage
    var install: () -> Void
    var cancel: () -> Void

    var body: some View {
        switch stage {
        case .downloading(let progress, _):
            HStack(spacing: 6) {
                if let progress {
                    ProgressView(value: progress)
                        .frame(width: 48)
                } else {
                    ProgressView().controlSize(.mini)
                }
                Button(role: .cancel, action: cancel) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
            }
        default:
            Button(action: install) {
                Image(systemName: stage.symbol)
                    .foregroundStyle(stage.tint)
            }
            .buttonStyle(.plain)
            .disabled(!stage.isActionable)
            .accessibilityLabel(stage.title)
        }
    }
}
