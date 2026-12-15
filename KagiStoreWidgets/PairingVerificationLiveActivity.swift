// Copyright (c) KagiStore. All rights reserved.

import ActivityKit
import KagiStoreNetwork
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 17.0, *)
struct PairingVerificationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PairingVerificationActivityAttributes.self) { context in
            HStack(spacing: 14) {
                Image(
                    systemName: context.state.status == .verified
                        ? "checkmark.shield.fill" : "iphone.gen3.radiowaves.left.and.right"
                )
                    .font(.title2)
                    .foregroundStyle(context.state.status == .failed ? .red : .cyan)
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.attributes.title).font(.headline)
                    Text(context.state.verificationCode)
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .tracking(4)
                    Text(statusText(context.state.status)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding()
            .activityBackgroundTint(.black.opacity(0.88))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                        .foregroundStyle(.cyan)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.title).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 3) {
                        Text(context.state.verificationCode)
                            .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                            .tracking(5)
                        Text(statusText(context.state.status)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
            } compactTrailing: {
                Text(String(context.state.verificationCode.suffix(2))).monospacedDigit()
            } minimal: {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
            }
        }
    }

    private func statusText(_ status: PairingActivityStatus) -> String {
        switch status {
        case .waiting: "Waiting for verification"
        case .verifying: "Verifying code"
        case .verified: "Verified"
        case .failed: "Verification failed"
        case .cancelled: "Cancelled"
        }
    }
}
