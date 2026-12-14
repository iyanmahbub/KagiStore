// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import SwiftUI
import UIKit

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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var activeDownloads: [ManagedDownload] {
        manager.downloads.filter { $0.status == .downloading || $0.status == .queued }
    }

    var body: some View {
        if manager.activeCount > 0, let lead = activeDownloads.first {
            Button(action: onOpenDownloads) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.14), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: min(1, max(0.035, manager.aggregateProgress)))
                        .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82),
                            value: manager.aggregateProgress
                        )
                    Image(systemName: "arrow.down")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.tint)
                    if activeDownloads.count > 1 {
                        Text("\(activeDownloads.count)")
                            .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(.tint, in: Circle())
                            .offset(x: 19, y: -19)
                    }
                }
                .frame(width: 52, height: 52)
                .background(bubbleBackground)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Downloads active")
            .accessibilityValue("\(activeDownloads.count) active, \(lead.progressPercentText)")
            .accessibilityHint("Opens the downloads console")
            .accessibilityIdentifier("downloads.floating-bubble")
            .transition(reduceMotion ? .identity : .scale(scale: 0.86).combined(with: .opacity))
        } else {
            SigningActivityCapsule(activities: activities, reduceMotion: reduceMotion)
        }
    }

    @ViewBuilder
    private var bubbleBackground: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            Circle().fill(.clear).glassEffect(.regular.interactive(), in: Circle())
        } else if reduceTransparency {
            Circle().fill(Color(uiColor: .secondarySystemBackground))
        } else {
            Circle().fill(.ultraThinMaterial)
        }
        #else
        if reduceTransparency {
            Circle().fill(Color(uiColor: .secondarySystemBackground))
        } else {
            Circle().fill(.ultraThinMaterial)
        }
        #endif
    }

}
