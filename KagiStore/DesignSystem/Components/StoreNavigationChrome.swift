//
//  StoreNavigationChrome.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The App Store's own navigation chrome: a real `NavigationStack` around the
/// screen, the system's large title, and a bar that turns translucent while the
/// content travels underneath it.
///
/// The screens used to draw their titles by hand inside an inset bar. Apple's
/// title is not a drawing — it is the navigation bar's, which means it collapses
/// at exactly the right moment, inherits the material, respects content margins
/// and animates back with the scroll gesture. Wrapping the screen here gets all
/// of that without disturbing the body of any screen: the chain keeps its own
/// indentation and its own presentation modifiers, and the title is applied on
/// top.
struct StoreNavigationChrome<Toolbar: ToolbarContent>: ViewModifier {
    let title: String
    @ToolbarContentBuilder var toolbar: () -> Toolbar

    /// Explicit, because a synthesized memberwise initialiser does not run the
    /// result builder on its parameter: without this, every multi-item toolbar
    /// would have to be wrapped by the caller.
    init(title: String, @ToolbarContentBuilder toolbar: @escaping () -> Toolbar) {
        self.title = title
        self.toolbar = toolbar
    }

    func body(content: Content) -> some View {
        NavigationStack {
            content
                .navigationTitle(LocalizedStringKey(title))
                .navigationBarTitleDisplayMode(.large)
                .toolbar { toolbar() }
        }
    }
}

extension View {
    /// Wraps a root screen in the App Store's navigation chrome. The bar stays
    /// transparent at rest and takes the system's translucent material once
    /// content scrolls beneath it, which a hand-drawn bar cannot do.
    func storeNavigation<Toolbar: ToolbarContent>(
        title: String,
        @ToolbarContentBuilder toolbar: @escaping () -> Toolbar
    ) -> some View {
        modifier(StoreNavigationChrome(title: title, toolbar: toolbar))
    }
}

/// The avatar glyph: a monogram disc, tinted by the active accent so the corner
/// belongs to the theme instead of sitting on top of it.
struct StoreAvatarGlyph: View {
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.95), tint.opacity(0.55)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text("K")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 30, height: 30)
        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .contentShape(Circle())
    }
}

/// The App Store's acquisition pill: `GET` becomes a spinner, the spinner
/// becomes a circular progress ring, and the ring becomes `OPEN`.
///
/// The pill is deliberately one control rather than three: the width never
/// jumps, the label cross-fades inside a fixed frame, and the ring is drawn over
/// the same 22-point circle the glyph occupies, so a download in flight looks
/// like the same object that started it.
struct StoreAcquirePill: View {
    enum Phase: Equatable {
        /// Nothing acquired yet: the pill offers the download.
        case get
        /// Work in flight. `progress` is `0...1`, or `nil` while the size is
        /// still unknown — then the pill shows the system spinner instead of a
        /// ring that would have to invent a number.
        case working(progress: Double?)
        /// Acquired: the pill offers the app.
        case open
    }

    let phase: Phase
    /// Fixed label for `GET` — a version-aware caller passes "UPDATE".
    var title: String = "GET"
    var isInteractive: Bool = true
    var action: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBusy: Bool {
        if case .working = phase { return true }
        return false
    }

    var body: some View {
        Group {
            if isInteractive {
                Button(action: action) {
                    pillSurface
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(accessibilityLabel))
                .accessibilityIdentifier("store.acquirePill")
            } else {
                pillSurface
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: phase)
    }

    private var pillSurface: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(Theme.accentSoft)

            content
                .padding(.horizontal, 14)
        }
        .frame(width: 84, height: 30)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .get:
            label(title)
        case .open:
            label("OPEN")
        case .working(let progress):
            if let progress {
                ZStack {
                    Circle()
                        .stroke(Theme.accent.opacity(0.22), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: max(0.02, min(1, progress)))
                        .stroke(
                            Theme.accent,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 18, height: 18)
                .accessibilityValue(Text("\(Int((progress * 100).rounded())) percent"))
            } else {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Theme.accent)
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(LocalizedStringKey(text))
            .font(.system(size: 13, weight: .bold))
            .textCase(.uppercase)
            .foregroundStyle(Theme.accent)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var accessibilityLabel: String {
        switch phase {
        case .get: return title
        case .open: return "Open"
        case .working: return "Acquiring"
        }
    }
}
