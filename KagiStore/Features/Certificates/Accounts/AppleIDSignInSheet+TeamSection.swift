// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct AppleIDSignedInTeamSection: View {
    let teamName: String
    let teamIdentifier: String
    let needsUDIDEnrollment: Bool
    let deviceLookupUnavailable: Bool
    let isStartingUDIDEnrollment: Bool
    let enrollmentMessage: String?
    let onExportCertificate: () -> Void
    let onStartUDIDEnrollment: () -> Void

    var body: some View {
        Section {
            LabeledContent("Team name", value: teamName)
            HStack {
                Label("Free Developer", systemImage: "person.crop.circle.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.blue.opacity(0.12), in: Capsule())
                Spacer()
                Text(teamIdentifier)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Label("Apple ID connected and saved securely.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.footnote)
            Button(action: onExportCertificate) {
                Label("Export signing certificate (.p12)", systemImage: "square.and.arrow.up")
            }
            Text("A 7-day profile is generated for each app when you sign it.")
                .font(.footnote).foregroundStyle(.secondary)
            if needsUDIDEnrollment {
                Button(action: onStartUDIDEnrollment) {
                    HStack {
                        Label("Detect UDID via Profile", systemImage: "iphone.radiowaves.left.and.right")
                        Spacer()
                        if isStartingUDIDEnrollment { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(isStartingUDIDEnrollment)
                Text("Apple could not identify a unique registered iPhone or iPad for this device. "
                     + "Tap Allow → Open Settings → Profile Downloaded → Install; KagiStore will reopen automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if deviceLookupUnavailable {
                Text("Apple sign-in succeeded, but the device list could not be checked. "
                     + "Enter or paste a UDID below, then retry detection after refreshing the account.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let enrollmentMessage {
                Text(enrollmentMessage)
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Team") }
    }
}
