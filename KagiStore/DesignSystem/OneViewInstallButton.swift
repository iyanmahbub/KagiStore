// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import SwiftUI

/// Primary acquisition affordance with a spring transition into live transfer progress.
public struct OneViewInstallButton: View {
    public enum Stage: Equatable {
        case available
        case downloading(progress: Double?, detail: String, speed: String?, eta: String?)
        case completed
        case failed(String)
        case unavailable(String)

        public init(download: ManagedDownload?) {
            guard let download else {
                self = .available
                return
            }
            switch download.status {
            case .queued:
                self = .downloading(progress: 0, detail: "Queued", speed: nil, eta: nil)
            case .wifiDeferred:
                self = .downloading(progress: 0, detail: "Queued for Wi-Fi", speed: nil, eta: nil)
            case .signingOnly:
                self = .downloading(progress: 0, detail: "Signing", speed: nil, eta: nil)
            case .downloading:
                self = .downloading(
                    progress: download.progress,
                    detail: "Downloading",
                    speed: download.speedDescription,
                    eta: download.etaDescription
                )
            case .paused:
                self = .downloading(progress: download.progress, detail: "Paused", speed: nil, eta: nil)
            case .completed:
                self = .completed
            case .failed:
                self = .failed(download.errorMessage ?? "The download failed.")
            }
        }

        var title: String {
            switch self {
            case .available: "Get"
            case .downloading(_, let detail, _, _): detail
            case .completed: "Open"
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
            case .available, .failed, .completed: true
            case .downloading, .unavailable: false
            }
        }

        var isCompleted: Bool {
            if case .completed = self { return true }
            return false
        }

        var isDownloading: Bool {
            if case .downloading = self { return true }
            return false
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
    var open: () -> Void

    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    public var body: some View {
        Group {
            switch stage {
            case .downloading(let progress, let detail, let speed, let eta):
                HStack(spacing: 9) {
                    DownloadProgressRing(progress: progress)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(detail)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        if let speed, let eta {
                            HStack(spacing: 5) {
                                Text(speed)
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                                Text("·").foregroundStyle(.tertiary)
                                Text("\(eta) left")
                                    .contentTransition(reduceMotion ? .identity : .numericText())
                            }
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                    }
                    Button(role: .cancel, action: cancel) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 28, height: 28)
                            .foregroundStyle(.secondary)
                            .background(Color.secondary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel download")
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Capsule().fill(.thinMaterial))
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
                .transition(reduceMotion ? .identity : .scale(scale: 0.9).combined(with: .opacity))
            default:
                Button(action: stage.isCompleted ? open : install) {
                    Label(stage.title, systemImage: stage.symbol)
                        .font(.subheadline.weight(.semibold))
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .symbolEffect(.bounce, value: stage.isCompleted && !reduceMotion)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Capsule())
                .tint(stage.tint)
                .disabled(!stage.isActionable)
                .accessibilityHint(accessibilityHint)
                .transition(reduceMotion ? .identity : .scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.78),
            value: stage
        )
    }

    private var accessibilityHint: String {
        switch stage {
        case .available: "Downloads and stages the archive for signing."
        case .completed: "The archive is ready in your Library for signing."
        case .failed(let message): message
        case .unavailable(let reason): reason
        case .downloading: "Transfer in progress."
        }
    }
}

private struct DownloadProgressRing: View {
    let progress: Double?

    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.14), lineWidth: 3)
            if let progress {
                Circle()
                    .trim(from: 0, to: min(1, max(0, progress)))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(
                        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82),
                        value: progress
                    )
                Text("\(Int((progress * 100).rounded()))")
                    .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(reduceMotion ? .identity : .numericText())
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

/// Compact variant used inside list rows where vertical space is tight.
struct OneViewInstallCompactButton: View {
    let stage: OneViewInstallButton.Stage
    var install: () -> Void
    var cancel: () -> Void

    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    var body: some View {
        switch stage {
        case .downloading(let progress, _, _, _):
            HStack(spacing: 6) {
                DownloadProgressRing(progress: progress)
                Button(role: .cancel, action: cancel) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }
        default:
            Button(action: install) {
                Image(systemName: stage.symbol)
                    .foregroundStyle(stage.tint)
                    .symbolEffect(.bounce, value: stage.isCompleted && !reduceMotion)
            }
            .buttonStyle(.plain)
            .disabled(!stage.isActionable)
            .accessibilityLabel(stage.title)
        }
    }
}
