// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// OCSP cadence and retry policy consumed by certificate health and signing workflows.
struct SigningSettingsSection: View {
    @AppStorage("ocspCheckFrequencyDays") private var ocspFrequencyDays = 1
    @AppStorage("signingRetryCount") private var retryCount = 1

    var body: some View {
        Section("Signing & Revocation Checks") {
            Picker("OCSP check frequency", selection: $ocspFrequencyDays) {
                Text("Daily").tag(1)
                Text("Every 3 days").tag(3)
                Text("Weekly").tag(7)
                Text("Every 2 weeks").tag(14)
            }
            Stepper("Apple ID network retries: \(retryCount)", value: $retryCount, in: 0...5)
            Text(
                "Only retryable network interruptions are retried. "
                    + "Local validation and credential errors are not retried."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(
                "Revocation responses are checked against the certificate issuer "
                    + "and cached with the certificate record."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("core.signing-policies")
    }
}
