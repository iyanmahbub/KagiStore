//
//  AppLockGate.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import LocalAuthentication
import SwiftUI
import UIKit

/// The Face ID lock, in front of the app rather than beside it.
///
/// A signing app holds private keys and Apple ID sessions, so "locked" has to
/// mean "not on screen yet". The gate covers the shell until the device
/// authenticates, and it fails open on purpose: a device with no passcode, no
/// biometrics, or an authentication that errors would otherwise be a permanent
/// lockout. When the preference is off, or the hardware cannot answer, the app
/// is simply shown — and the Profile Hub says which of those it is, so the
/// switch is never a lie.
struct AppLockGate<Content: View>: View {
    @AppStorage(AppPreferences.faceIDLockKey) private var lockEnabled = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var lastFailure: String?

    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    private var isLocked: Bool { lockEnabled && !isUnlocked }

    var body: some View {
        ZStack {
            content
                .blur(radius: isLocked ? 18 : 0)
                .allowsHitTesting(!isLocked)
                .accessibilityHidden(isLocked)

            if isLocked {
                lockScreen
                    .transition(.opacity)
            }
        }
        .task {
            // A launch that already unlocked does not ask again; one that has
            // never asked does, and a device that cannot answer is let through.
            if lockEnabled, !isUnlocked {
                await unlock()
            } else if !lockEnabled {
                isUnlocked = true
            }
        }
        .onChange(of: lockEnabled) { _, enabled in
            if !enabled { isUnlocked = true }
        }
        .onChange(of: scenePhase) { _, phase in
            // Backgrounding relocks: the lock is about what is on screen.
            if phase == .background, lockEnabled { isUnlocked = false }
        }
    }

    private var lockScreen: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(Theme.accent)
            Text("KagiStore is locked")
                .font(.title3.weight(.semibold))
            Text("Unlock with Face ID or your passcode to see your apps, certificates, and account.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let lastFailure {
                Text(lastFailure)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button {
                Task { await unlock() }
            } label: {
                Label(isAuthenticating ? "Unlocking…" : "Unlock", systemImage: "faceid")
                    .font(.headline)
                    .frame(maxWidth: 240)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(isAuthenticating)
            .accessibilityIdentifier("appLock.unlock")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }

    /// Asks the device for the user, and unlocks on success.
    ///
    /// `.deviceOwnerAuthentication` allows the passcode as well as biometrics,
    /// which is what makes the lock usable on a phone whose Face ID is covered.
    private func unlock() async {
        guard !isAuthenticating else { return }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // No passcode, no biometrics: nothing to authenticate against, so a
            // lock here would be permanent. Fail open and say why.
            lastFailure = "This device has no passcode or biometrics, so the lock cannot apply."
            isUnlocked = true
            return
        }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let granted = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock KagiStore to reach your signing identities.")
            if granted {
                lastFailure = nil
                isUnlocked = true
            } else {
                lastFailure = "The device did not confirm it was you."
            }
        } catch {
            lastFailure = error.localizedDescription
        }
    }
}
