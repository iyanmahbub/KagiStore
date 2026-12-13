// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Floating capsule for the Signing and Installing steps that follow a download.
///
/// It shows in the same place as the download capsule, so one install reads as a single flow:
/// downloading, signing, installing.
struct SigningActivityCapsule: View {
    let activities: [SigningActivity]
    let reduceMotion: Bool

    private var lead: SigningActivity? { activities.first }

    private var distinctAppCount: Int {
        Set(activities.map(\.name)).count
    }

    private var title: String {
        guard let lead else { return "" }
        return distinctAppCount > 1 ? "\(distinctAppCount) apps in progress" : lead.name
    }

    private var statusLine: String {
        switch lead?.phase {
        case .installing: "Installing on this device"
        case .signing, nil: "Signing"
        }
    }

    private var symbol: String {
        lead?.phase == .installing ? "arrow.down.app.fill" : "signature"
    }

    var body: some View {
        if lead != nil {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3)
                    .symbolEffect(.pulse, isActive: !reduceMotion)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(statusLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                ProgressView()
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
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(statusLine): \(title)")
            .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
        }
    }
}
