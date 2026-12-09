// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Controls the launch destination and organization of the primary navigation.
struct NavigationPreferencesSection: View {
    let router: TabRouter

    @AppStorage("defaultLaunchTab") private var launchTab = AppTab.home.rawValue
    @AppStorage("floatingActionDestination")
    private var floatingActionRawValue = FloatingActionDestination.search.rawValue
    @State private var showingResetConfirmation = false

    var body: some View {
        @Bindable var router = router
        return Group {
            Section("Navigation") {
                Picker("Default launch tab", selection: $launchTab) {
                    ForEach(router.visibleTabs) { tab in
                        Text(tab.title).tag(tab.rawValue)
                    }
                }
                Picker("Bottom-right action", selection: $floatingActionRawValue) {
                    ForEach(FloatingActionDestination.allCases) { destination in
                        Label(destination.title, systemImage: destination.symbol)
                            .tag(destination.rawValue)
                    }
                }
                Text(
                    "Search has its own tab. The bottom-right action is only shown on the "
                        + "iOS 17 navigation fallback."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            Section {
                ForEach(Array(router.tabOrder.enumerated()), id: \.element) { index, tab in
                    navigationRow(tab, index: index, router: router)
                }
            } header: {
                HStack {
                    Text("Primary Tabs")
                    Spacer()
                    Button("Reset") { showingResetConfirmation = true }
                        .font(.caption.weight(.semibold))
                }
            } footer: {
                Text(
                    "Choose which destinations appear, pin favorites to the start of navigation, "
                        + "and change their order. Search stays in the system Search position."
                )
            }
            .alert("Reset Navigation?", isPresented: $showingResetConfirmation) {
                Button("Reset", role: .destructive) { router.resetNavigation() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Restore the five default tabs, show every destination, and launch on Home.")
            }
        }
    }

    private func navigationRow(_ tab: AppTab, index: Int, router: TabRouter) -> some View {
        HStack(spacing: 12) {
            Label(tab.title, systemImage: tab.symbol)
                .labelStyle(.titleAndIcon)
            if router.pinnedTabs.contains(tab) {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Pinned")
            }
            Spacer(minLength: 4)
            Menu {
                Toggle(
                    "Show in tabs",
                    isOn: Binding(
                        get: { !router.hiddenTabs.contains(tab) },
                        set: { router.setVisible($0, for: tab) }
                    )
                )
                if tab != .search {
                    Toggle(
                        "Pin to navigation top",
                        isOn: Binding(
                            get: { router.pinnedTabs.contains(tab) },
                            set: { router.setPinned($0, for: tab) }
                        )
                    )
                    Divider()
                    Button("Move Earlier", systemImage: "arrow.up") { router.move(tab, by: -1) }
                        .disabled(index == 0)
                    Button("Move Later", systemImage: "arrow.down") { router.move(tab, by: 1) }
                        .disabled(index >= TabRouter.primaryTabs.count - 2)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Configure \(tab.title) tab")
        }
        .contentShape(Rectangle())
    }
}
