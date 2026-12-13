// Copyright (c) KagiStore. All rights reserved.

import Signing
import SwiftUI

extension AppleIDSignInSheet {
    /// The progress card stays out of the layout while the form is idle, so the credentials show first.
    @ViewBuilder
    var signInProgressSection: some View {
        if showsSignInProgress {
            Section {
                AppleIDSignInProgressView(
                    progress: signInProgress,
                    statusText: signInStage,
                    onRetry: { Task { await signIn() } }
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// Reveals the card when a sign-in starts or when any stage completes or fails.
    var showsSignInProgress: Bool {
        isSigningIn || signInProgress.hasActivity
    }

    var signInAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.78)
    }

    @MainActor
    func applySignInProgress(_ event: AppleIDSignInProgressEvent) {
        withAnimation(signInAnimation) {
            switch event {
            case .reset:
                signInProgress.reset()
                signInStage = "Preparing secure device credentials…"
            case .started(let stage):
                _ = signInProgress.start(stage)
                signInStage = stage.subtitle
            case .completed(let stage):
                _ = signInProgress.complete(stage)
                if stage == .signingCertificateSetup { signInStage = "Signing identity ready." }
            case .replacingDevelopmentCertificate:
                signInStage = "Replacing existing development certificate…"
            case .developmentCertificateReplaced:
                signInStage = AppleIDSignInStage.signingCertificateSetup.subtitle
            }
        }
    }

    @MainActor
    func failSignInProgress(_ message: String) {
        withAnimation(signInAnimation) {
            _ = signInProgress.failActiveStage(message: message)
        }
    }
}

private struct AppleIDSignInProgressView: View {
    let progress: AppleIDSignInProgress
    let statusText: String
    let onRetry: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sign-in progress")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(progress.percentage)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .contentTransition(reduceMotion ? .opacity : .numericText())
            }
            ProgressView(value: Double(progress.completedCount), total: Double(AppleIDSignInStage.allCases.count))
                .tint(AppTheme.accent)
                .animation(animation, value: progress.completedCount)
            Text(statusText)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(AppleIDSignInStage.allCases) { stage in
                    stageRow(stage)
                }
            }
            if progress.hasFailure {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.accent)
                .padding(.top, 8)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(animation, value: progress.statuses)
        .accessibilityElement(children: .contain)
    }

    private func stageRow(_ stage: AppleIDSignInStage) -> some View {
        let status = progress.status(for: stage)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                stageIcon(stage, status: status)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stage.title)
                        .font(.caption.weight(status == .active || status == .failed ? .semibold : .medium))
                    Text(stage.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message = progress.failureMessage(for: stage) {
                        Text(message)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .transition(.opacity)
                            .accessibilityLabel("Sign-in error: \(message)")
                    }
                }
                Spacer(minLength: 0)
            }
            if stage.rawValue < AppleIDSignInStage.allCases.count - 1 {
                Capsule()
                    .fill(status == .completed ? AppTheme.accent : Color.secondary.opacity(0.18))
                    .frame(width: 3, height: 15)
                    .padding(.leading, 10)
                    .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func stageIcon(_ stage: AppleIDSignInStage, status: AppleIDSignInStageStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.tertiary)
                .overlay(Text("\(stage.rawValue + 1)").font(.system(size: 9, weight: .medium)))
        case .active:
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(AppTheme.accent)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .contentTransition(.opacity)
        }
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.78)
    }
}
