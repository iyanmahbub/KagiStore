// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Follow-up rules that run after an app is imported, signed, or installed.
struct SigningAutomationSettingsSection: View {
    @AppStorage(SigningAutomationRules.Key.autoSign) private var autoSign = false
    @AppStorage(SigningAutomationRules.Key.installAfterSigning) private var installAfterSigning = false
    @AppStorage(SigningAutomationRules.Key.deleteAfterSigning) private var deleteAfterSigning = false
    @AppStorage(SigningAutomationRules.Key.deleteAfterInstalling) private var deleteAfterInstalling = false

    private var removesEveryArchive: Bool {
        SigningAutomationRules(
            deleteAfterSigning: deleteAfterSigning,
            deleteAfterInstalling: deleteAfterInstalling
        ).removesEveryArchive
    }

    var body: some View {
        Section("Signing Rules") {
            Toggle("Auto Sign", isOn: $autoSign)
            Toggle("Install After Signing", isOn: $installAfterSigning)
            Toggle("Delete After Signing", isOn: $deleteAfterSigning)
            Toggle("Delete After Installing", isOn: $deleteAfterInstalling)
            Text(
                "Auto Sign signs new imports with your default certificate or Free Apple ID. "
                    + "Install After Signing sends the signed app to this device over the pairing tunnel. "
                    + "Delete After Signing removes the unsigned archive KagiStore holds. "
                    + "Delete After Installing removes the signed archive. "
                    + "Files you picked from Files are never deleted."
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
        }
        .id("automation.signing-rules")
    }
}
