// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import SwiftUI

/// Floating download bar shown above the tab bar on every screen while transfers are active.
///
/// Tapping it jumps to the Downloads console, so a long install does not require hunting
/// through tabs. Once downloads finish it carries on with the signing and installing steps.
/// It hides itself when everything is idle and honours Reduce Motion.
struct DownloadProgressOverlay: View {
    @Bindable var manager: DownloadManager
    var activities: [SigningActivity] = []
    var onOpenDownloads: () -> Void

    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    private var activeDownloads: [ManagedDownload] {
        manager.downloads.filter { $0.status == .downloading || $0.status == .queued }
    }

    var body: some View {
        if let lead = activeDownloads.first {
            Button(action: onOpenDownloads) {
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .symbolEffect(.pulse, isActive: !reduceMotion)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(activeDownloads.count == 1 ? lead.name : "\(activeDownloads.count) downloads")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(lead.statusLine)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(lead.progressPercentText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: manager.aggregateProgress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background {
                    if #available(iOS 26.0, *) {
                        Capsule().fill(.clear).crystalGlass(in: Capsule())
                    } else {
                        Capsule().fill(.regularMaterial)
                    }
                }
                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.1)) }
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Downloads active")
            .accessibilityValue(lead.statusLine)
            .accessibilityHint("Opens the downloads console")
            .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            .modifier(ProgressBubbleGlow(reduceMotion: reduceMotion))
        } else {
            SigningActivityCapsule(activities: activities, reduceMotion: reduceMotion)
        }
    }
}

private struct ProgressBubbleGlow: ViewModifier {
    let reduceMotion: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.phaseAnimator([false, true]) { bubble, isGlowing in
                bubble
                    .background {
                        Capsule()
                            .fill(Color.accentColor.opacity(isGlowing ? 0.08 : 0.025))
                            .blur(radius: isGlowing ? 10 : 4)
                    }
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.accentColor.opacity(isGlowing ? 0.17 : 0.06), lineWidth: 1)
                    }
                    .shadow(
                        color: Color.accentColor.opacity(isGlowing ? 0.16 : 0.04),
                        radius: isGlowing ? 12 : 4,
                        y: 4
                    )
            } animation: { _ in
                .easeInOut(duration: 1.2)
            }
        }
    }
}
