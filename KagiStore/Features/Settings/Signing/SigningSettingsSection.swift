// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// OCSP cadence and retry policy consumed by certificate health and signing workflows.
struct SigningSettingsSection: View {
    @AppStorage("ocspCheckFrequencyHours") private var ocspFrequencyHours = 24
    @AppStorage("signingRetryCount") private var retryCount = 1

    var body: some View {
        Section {
            Picker("OCSP check frequency", selection: $ocspFrequencyHours) {
                Text("Every Refresh").tag(0)
                Text("Hourly").tag(1)
                Text("Every 6 hours").tag(6)
                Text("Daily").tag(24)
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
        } header: { Text("Signing & Revocation Checks") }
        .id("core.signing-policies")
    }
}
