//
//  StoreTabHeader.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The root header every tab wears: the corner action on the left, the App
/// Store's large left-aligned title beside it, the tab's own actions, and the
/// Profile Hub avatar on the right.
///
/// The old bar centred the title inside fixed 92-point columns, so a screen with
/// two actions — the Library, with downloads and the import menu — drew its `+`
/// underneath the avatar. Nothing here is measured in fixed columns: the title
/// takes what it needs and shrinks before it truncates, and the controls are
/// laid out at one-spacing increments with nothing overlapping.
///
/// There is no subtitle. A date under "Today" and a count under "Library" made
/// five tabs look like five different designs; the App Store has one, and it is
/// a title. Condensing is driven by the list underneath: `StoreHeaderScroll`
/// reports how far it has scrolled and the title steps down to navigation-bar
/// size. On iOS 18 and later that reading comes from the scroll view itself;
/// older releases keep the large title, because a reading that half works is
/// worse than no reading.
struct StoreTabHeader<Leading: View, Trailing: View>: View {
    /// The one spacing used between header controls, so two actions and an
    /// avatar are as evenly spaced as one action and an avatar.
    static var actionSpacing: CGFloat { Theme.Spacing.controlGap }

    let title: String
    /// `0` at rest, `1` once the list is scrolled.
    let condenseProgress: CGFloat
    let leading: Leading
    let trailing: Trailing

    init(
        title: String,
        condenseProgress: CGFloat = 0,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.condenseProgress = condenseProgress
        self.leading = leading()
        self.trailing = trailing()
    }

    private var isCondensed: Bool { condenseProgress >= 0.5 }

    var body: some View {
        HStack(alignment: .center, spacing: Self.actionSpacing) {
            leading

            Text(LocalizedStringKey(title))
                .font(isCondensed ? .title3.weight(.semibold) : .largeTitle.weight(.bold))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("store.root.\(title.lowercased())")

            HStack(spacing: Self.actionSpacing) {
                trailing
                StoreAvatarButton()
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, Theme.Spacing.cardPadding)
        .padding(.top, isCondensed ? 4 : 8)
        .padding(.bottom, 8)
        .background {
            // The list scrolls underneath this bar. At rest it is the faintest
            // frosted pane — cards tint through it — and it thickens as the list
            // travels, which is what the App Store's bar does. There is no opaque
            // fill anywhere: an opaque header is the black band this replaces.
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .opacity(0.35 + 0.5 * min(1, max(0, condenseProgress)))
                // The App Store's hairline: present, but never a rule.
                Rectangle()
                    .fill(Theme.separator)
                    .frame(height: 0.5)
            }
        }
        .appAnimation(AppMotion.standard, value: isCondensed)
    }
}

/// The circular Profile Hub avatar, in the top-trailing corner of every root
/// screen. It asks the environment to present the hub rather than presenting a
/// sheet itself, so the shell owns one presentation and one dismissal.
struct StoreAvatarButton: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        Button {
            environment.profileRequest = ProfileSheetRequest(target: .hub)
        } label: {
            // A monogram disc, which is what the App Store's account circle is:
            // a filled avatar, not an outlined glyph.
            StoreAvatarGlyph(tint: Theme.accent)
                .frame(width: 34, height: 34)
                .frame(width: Theme.Control.minimumHitTarget, height: Theme.Control.minimumHitTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile")
        .accessibilityHint("Opens your account, certificates, and app settings")
        .accessibilityIdentifier("profile.open")
    }
}

/// A header icon button: the corner actions and the per-tab controls are the
/// same 44-point control with the same accessible hit target.
struct StoreHeaderButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var identifier: String?
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: Theme.Control.iconPointSize, weight: .medium))
                .foregroundStyle(isEnabled ? Theme.accent : Color.secondary)
                .frame(width: Theme.Control.minimumHitTarget, height: Theme.Control.minimumHitTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(identifier ?? "")
    }
}

/// Reports how far a list has scrolled under a `StoreTabHeader`.
///
/// The value is clamped to `0...1` over the first 28 points of travel: the
/// header condenses within a flick, and a bounce at the top never condenses it,
/// while `scrollSplit` carries the same distance over a longer run so the
/// bottom bar splits only once the user is really moving.
struct StoreHeaderScroll: ViewModifier {
    @Binding var progress: CGFloat
    @Binding var split: CGFloat

    /// The scroll distance over which the title condenses.
    private static var condenseDistance: CGFloat { Theme.Motion.headerCondenseDistance }
    /// Where the bottom bar splits, and how far back it must come before it
    /// un-splits. The distance between the two is the dead band that stops a
    /// resting thumb from flipping the bar twice a second.
    private static var splitThreshold: CGFloat { Theme.Motion.tabRailSplitThreshold }
    private static var splitDeadBand: CGFloat { Theme.Motion.tabRailSplitDeadBand }
    /// The one spring both shapes animate with.
    static var splitAnimation: Animation { .spring(response: 0.36, dampingFraction: 0.84) }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                let condensed = min(1, max(0, offset / Self.condenseDistance))
                if abs(condensed - progress) > 0.01 {
                    progress = condensed
                }
                let splitValue = Self.splitValue(for: offset, current: split)
                guard splitValue != split else { return }
                withAnimation(Self.splitAnimation) {
                    split = splitValue
                }
            }
        } else {
            content
        }
    }

    /// `1` past the threshold, `0` before it, and whatever it already was in
    /// between: a sixteen-point dead band rather than a knife-edge comparison.
    static func splitValue(for offset: CGFloat, current: CGFloat) -> CGFloat {
        if offset > splitThreshold + splitDeadBand { return 1 }
        if offset < splitThreshold - splitDeadBand { return 0 }
        return current
    }
}

extension View {
    /// Feeds the header's condense amount, and the bottom bar's split amount,
    /// from the list this is applied to.
    func tracksStoreHeader(
        _ progress: Binding<CGFloat>,
        scrollSplit: Binding<CGFloat>
    ) -> some View {
        modifier(StoreHeaderScroll(progress: progress, split: scrollSplit))
    }

    /// The header-only variant, for screens that do not feed the bottom bar.
    func tracksStoreHeader(_ progress: Binding<CGFloat>) -> some View {
        modifier(StoreHeaderScroll(progress: progress, split: .constant(0)))
    }
}
