// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// OCSP cadence and batch-signing behaviour used by the signing engines.
struct SigningSettingsSection: View {
    @AppStorage("ocspCheckFrequencyDays") private var ocspFrequencyDays = 1
    @AppStorage("batchSigningConcurrency") private var batchConcurrency = 1
    @AppStorage("signingRetryCount") private var retryCount = 1

    var body: some View {
        Section("Signing") {
            Picker("OCSP check frequency", selection: $ocspFrequencyDays) {
                Text("Daily").tag(1)
                Text("Every 3 days").tag(3)
                Text("Weekly").tag(7)
                Text("Every 2 weeks").tag(14)
            }
            Stepper("Batch retries: \(retryCount)", value: $retryCount, in: 0...5)
            Text("""
    Revocation responses are checked against the certificate issuer and cached with the
    certificate record. Batch signing retries failed archives before reporting a summary.
    """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
