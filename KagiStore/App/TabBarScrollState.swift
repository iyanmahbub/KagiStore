// Copyright (c) KagiStore. All rights reserved.

import Observation
import SwiftUI

/// Drives the custom tab-bar fallback on iOS 17; modern tabs use system scroll minimization.
@MainActor @Observable
final class TabBarScrollState {
    private(set) var isVisible = true
    private var activeTab: AppTab = .home
    private var lastOffset: CGFloat = 0
    private var hasOffset = false
    private var downwardDistance: CGFloat = 0
    private var upwardDistance: CGFloat = 0

    func select(_ tab: AppTab) {
        activeTab = tab
        resetOffset()
        setVisible(true)
    }

    private func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
    }

    func resetOffset() {
        lastOffset = 0
        hasOffset = false
        downwardDistance = 0
        upwardDistance = 0
    }

    func appear(for tab: AppTab) {
        guard activeTab == tab else { return }
        resetOffset()
        setVisible(true)
    }

    func update(offset: CGFloat, for tab: AppTab) {
        guard activeTab == tab else { return }
        let normalizedOffset = max(0, offset)
        guard hasOffset else {
            lastOffset = normalizedOffset
            hasOffset = true
            return
        }
        let delta = normalizedOffset - lastOffset
        lastOffset = normalizedOffset

        if normalizedOffset < 10 {
            setVisible(true)
            downwardDistance = 0
            upwardDistance = 0
        } else if delta > 0 {
            downwardDistance += delta
            upwardDistance = 0
            if downwardDistance >= 12 {
                setVisible(false)
                downwardDistance = 0
            }
        } else if delta < 0 {
            upwardDistance -= delta
            downwardDistance = 0
            if upwardDistance >= 8 {
                setVisible(true)
                upwardDistance = 0
            }
        }
    }
}

private struct TabBarScrollStateKey: EnvironmentKey {
    static let defaultValue: TabBarScrollState? = nil
}

extension EnvironmentValues {
    var tabBarScrollState: TabBarScrollState? {
        get { self[TabBarScrollStateKey.self] }
        set { self[TabBarScrollStateKey.self] = newValue }
    }
}

enum TabBarScrollCoordinateSpace {
    static let name = "kagistore.primary-tab-scroll"
}

struct TabBarScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Zero-height marker for an iOS 17-compatible scroll offset preference.
struct TabBarScrollMarker: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: TabBarScrollOffsetKey.self,
                value: max(0, -proxy.frame(in: .named(TabBarScrollCoordinateSpace.name)).minY)
            )
        }
        .frame(height: 0)
        .accessibilityHidden(true)
    }
}

private struct TabBarScrollTrackingModifier: ViewModifier {
    let tab: AppTab

    @Environment(\.tabBarScrollState) private var state

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: TabBarScrollCoordinateSpace.name)
            .onPreferenceChange(TabBarScrollOffsetKey.self) { offset in
                state?.update(offset: offset, for: tab)
            }
            .onAppear { state?.appear(for: tab) }
    }
}

extension View {
    func tracksTabBarScroll(for tab: AppTab) -> some View {
        modifier(TabBarScrollTrackingModifier(tab: tab))
    }
}
