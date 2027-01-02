//
//  AppPreferences.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The switches that are not a store: keys with defaults, in one place.
///
/// Each of these is read by `@AppStorage` in the Profile Hub and by the code
/// that honours it, so the key has to exist once. A string literal repeated in
/// two files is a switch that silently stops working in one of them.
enum AppPreferences {
    /// Whether interface actions play haptics. On by default: the platform
    /// convention, and the switch is there for people who dislike it.
    static let hapticsKey = "kagi.haptics.enabled"
    /// Whether the app asks for Face ID or the passcode on launch.
    static let faceIDLockKey = "kagi.faceIDLock.enabled"
    /// Whether the guided setup has been finished or skipped.
    static let onboardingCompletedKey = "kagi.onboarding.completed"
    /// Whether local expiry reminders are posted for profiles about to lapse.
    static let expiryRemindersKey = "kagi.expiryReminders.enabled"
}
