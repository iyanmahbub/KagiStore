// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Follow-up rules that run after an app is imported, signed, or installed.
struct SigningAutomationSettingsSection: View {
    @AppStorage(SigningAutomationRules.Key.autoSign) private var autoSign = false
    @AppStorage(SigningAutomationRules.Key.installAfterSigning) private var installAfterSigning = false
    @AppStorage(SigningAutomationRules.Key.deleteAfterSigning) private var deleteAfterSigning = false
    @AppStorage(SigningAutomationRules.Key.deleteAfterInstalling) private var deleteAfterInstalling = false
    @AppStorage(SettingsStorageKeys.signedArchiveRetentionPolicy)
    private var signedArchiveRetentionRawValue = SignedArchiveRetentionPolicy.keepLatest3.rawValue

    private var removesEveryArchive: Bool {
        SigningAutomationRules(
            deleteAfterSigning: deleteAfterSigning,
            deleteAfterInstalling: deleteAfterInstalling
        ).removesEveryArchive
    }

    var body: some View {
        Section {
            Toggle("Auto Sign on Import", isOn: $autoSign)
            Toggle("Install After Signing", isOn: $installAfterSigning)
            Toggle("Delete Unsigned IPA After Signing", isOn: $deleteAfterSigning)
            Picker("Signed Archive Retention", selection: $signedArchiveRetentionRawValue) {
                ForEach(SignedArchiveRetentionPolicy.allCases) { policy in
                    Text(policy.rawValue).tag(policy.rawValue)
                }
            }
            .accessibilityIdentifier("settings.signedArchiveRetention")
            Toggle("Delete Signed Copy After Confirmed Install", isOn: $deleteAfterInstalling)
            Text(
                "Auto Sign on Import signs new imports with your selected signing identity. "
                    + "Install After Signing sends the signed app to this device over the pairing tunnel. "
                    + "Unsigned source files are removed only from app-managed storage after a signed copy is saved. "
                    + "The signed copy is removed only after the device tunnel confirms installation. "
                    + "Files outside app-managed storage are never deleted. "
                    + "Signed Archive Retention removes only superseded signed files inside KagiStore storage; "
                    + "pinned records and files used by active jobs are protected."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            if removesEveryArchive {
                Label(
                    "With both delete rules on, no archive is left to renew the app from, "
                        + "so automatic renewal cannot re-sign it.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        } header: { Text("Signing Rules") }
        .id("automation.signing-rules")
    }
}
