//
//  QuickSigningSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Compact, non-destructive entry point into the full package Signing Studio.
/// It changes only the shared signing preference; the strict package review
/// remains the sole route that can queue signing.
struct QuickSigningSheet: View {
    let context: SigningStudioPackageContext

    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var environment: AppEnvironment

    @Environment(\.dismiss) private var dismiss

    private var targetPlan: InstallTargetPlan {
        InstallTargetResolver.plan(environment: environment)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "signature")
                        .font(.title2)
                        .frame(width: 48, height: 48)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(context.report.displayName)
                            .font(.headline)
                            .lineLimit(2)
                        Text(context.report.bundleIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Signing engine")
                        .font(.subheadline.weight(.semibold))
                    Picker(
                        "Signing engine",
                        selection: Binding(
                            get: { settingsStore.configuration.signingMode },
                            set: { settingsStore.setSigningMode($0) }))
                    {
                        ForEach(SigningBackendSelection.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(settingsStore.configuration.signingMode == .auto
                        ? "Auto chooses a compatible route from package requirements."
                        : settingsStore.configuration.signingMode.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Installation method")
                        .font(.subheadline.weight(.semibold))
                    ForEach(targetPlan.channels) { option in
                        HStack(spacing: 8) {
                            Image(systemName: option.isAvailable ? "checkmark.circle" : "minus.circle")
                                .foregroundStyle(option.isAvailable ? Theme.success : Theme.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(InstallTargetSelector.name(for: option.channel))
                                    .font(.subheadline)
                                if let reason = option.unavailability {
                                    Text(reason).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if option.channel == .export {
                                Text("Available")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Theme.success)
                            }
                        }
                    }
                }

                Spacer(minLength: 0)

                NavigationLink {
                    SigningStudioPackageReviewView(context: context)
                        .kagiEnvironment()
                } label: {
                    Text("Continue to Full Signing Workspace")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("signing.quick.continue")
            }
            .padding(20)
            .navigationTitle("Quick Signing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
