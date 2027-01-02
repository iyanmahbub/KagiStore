//
//  AppMotion.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit

/// The app's motion vocabulary, and the one place that knows motion
/// is optional.
///
/// Two idioms had grown side by side: bare `withAnimation(...)` calls
/// that ignored Reduce Motion entirely, and per-view
/// `accessibilityReduceMotion` checks that every new call site had to
/// remember. `withAppAnimation(_:_:)` and `.appAnimation(_:value:)`
/// answer the question once. The setting is read at fire time rather
/// than snapshotted, so turning it off in Control Centre takes effect
/// on the next interaction instead of needing a relaunch. The theme
/// system's animation toggle gates the same vocabulary.
enum AppMotion {
    /// A press, a toggle, a row arriving: fast enough not to feel
    /// like a transition.
    static let quick = Animation.spring(response: 0.28, dampingFraction: 0.82)

    /// A header or a sheet section changing size.
    static let standard = Animation.spring(response: 0.35, dampingFraction: 0.85)

    /// A card or a banner arriving.
    static let emphasized = Animation.spring(response: 0.5, dampingFraction: 0.7)

    /// A selection moving between segments or tabs.
    static let selection = Animation.snappy

    /// A colour or opacity crossfade.
    static let fade = Animation.easeInOut(duration: 0.25)

    /// Whether the user asked the system for less motion. Read per
    /// call, not cached.
    @MainActor
    static var isReduceMotionEnabled: Bool {
        UIAccessibility.isReduceMotionEnabled
    }

    /// The animation to use, or `nil` — which SwiftUI reads as "no
    /// animation" — when the user asked for less motion, or when the
    /// call site already passed `nil` for its own reasons.
    @MainActor
    static func resolved(_ animation: Animation?) -> Animation? {
        isReduceMotionEnabled || !AppearanceStore.snapshot().animationsEnabled
            ? nil
            : animation
    }
}

/// `withAnimation`, except it does nothing when the user asked for
/// less motion.
///
/// The body still runs; only the animation is dropped, so state
/// changes keep their ordering and their `onChange`/`task` side
/// effects.
@MainActor
func withAppAnimation(_ animation: Animation? = AppMotion.standard, _ body: () -> Void) {
    withAnimation(AppMotion.resolved(animation), body)
}

extension View {
    /// `.animation(_:value:)`, except it does nothing when the user
    /// asked for less motion.
    ///
    /// The curve is optional so a call site can keep its own gate —
    /// `hasAppeared ? .easeInOut(duration: 0.25) : nil`, an entrance
    /// that must not play on the first pass — without giving up
    /// Reduce Motion, which is applied on top.
    func appAnimation<V: Equatable>(_ animation: Animation? = AppMotion.standard, value: V) -> some View {
        modifier(AppAnimationModifier(animation: animation, value: value))
    }
}

private struct AppAnimationModifier<V: Equatable>: ViewModifier {
    let animation: Animation?
    let value: V

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var appearance = AppearanceStore.shared

    func body(content: Content) -> some View {
        content.animation(
            reduceMotion || !appearance.animationsEnabled ? nil : animation,
            value: value)
    }
}

/// Centralized, preference-aware tactile feedback for discrete app actions.
/// Native controls retain their platform feedback; custom actions call this
/// helper so the Profile Hub and Settings respect the same user preference.
enum AppHaptics {
    @MainActor
    static func selection() {
        let enabled =
            UserDefaults.standard.object(
                forKey: AppPreferences.hapticsKey
            ) as? Bool ?? true
        guard enabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @MainActor
    static func success() {
        let enabled =
            UserDefaults.standard.object(
                forKey: AppPreferences.hapticsKey
            ) as? Bool ?? true
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
