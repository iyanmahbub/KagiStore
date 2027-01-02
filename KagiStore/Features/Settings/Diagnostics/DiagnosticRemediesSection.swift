//
//  DiagnosticRemediesSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The failures the log revealed, with a fix for each.
///
/// The log below it is the evidence; this is the answer. Each row keeps the raw
/// code visible — a support thread will ask for it — and pairs it with the
/// sentence that explains it and the app action that actually resolves it.
///
/// `onFix` is optional on purpose. A host that can route (Settings, the Profile
/// Hub) passes the closure and gets buttons; a host that cannot still gets the
/// explanation, and no button that would do nothing.
struct DiagnosticRemediesSection: View {
    let remedies: [DiagnosticErrorTranslator.RemedyMatch]
    var onFix: ((DiagnosticErrorTranslator.Remedy) -> Void)?

    var body: some View {
        if !remedies.isEmpty {
            Section {
                ForEach(remedies) { remedy in
                    row(remedy)
                }
            } header: {
                Text("What went wrong")
            } footer: {
                Text(
                    "Recognised from this device's own log. Nothing here is sent anywhere: the codes are matched on-device."
                )
            }
            .accessibilityIdentifier("diagnostics.remedies")
        }
    }

    private func row(_ remedy: DiagnosticErrorTranslator.RemedyMatch) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(remedy.titleKey))
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Text(remedy.code)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .textSelection(.enabled)
            }
            Text(LocalizedStringKey(remedy.explanationKey))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let onFix {
                Button {
                    onFix(remedy.remedy)
                } label: {
                    Label(
                        LocalizedStringKey(remedy.remedy.actionTitleKey),
                        systemImage: "wrench.and.screwdriver"
                    )
                    .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(Theme.accent)
                .accessibilityIdentifier("diagnostics.fix.\(remedy.remedy.rawValue)")
            }
        }
        .padding(.vertical, 2)
    }
}
