// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Controls launch destination, tab visibility, pinning, and persistent drag order.
struct NavigationPreferencesSection: View {
    let router: TabRouter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("defaultLaunchTab") private var launchTab = AppTab.home.rawValue
    @AppStorage("useIPadSidebarLayout") private var useIPadSidebarLayout = true
    @State private var editMode: EditMode = .inactive
    @State private var showingResetConfirmation = false

    var body: some View {
        @Bindable var router = router
        return Group {
            Section {
                Picker("Default launch tab", selection: $launchTab) {
                    ForEach(TabRouter.defaultVisible) { tab in
                        Text(tab.title).tag(tab.rawValue)
                    }
                }
                Toggle("Use iPad sidebar layout", isOn: $useIPadSidebarLayout)
                Text(
                    "Search is integrated as the fifth tab on iOS 18 and later. On iOS 17, the fallback "
                        + "navigation keeps the same five storefront destinations."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } header: {
                Text("Navigation")
            }
            .id("general.navigation")

            Section {
                ForEach(router.tabOrder) { tab in
                    navigationRow(tab, router: router)
                }
                .onMove { source, destination in
                    withAnimation(reduceMotion ? nil : .snappy) {
                        router.move(fromOffsets: source, toOffset: destination)
                    }
                }
            } header: {
                HStack {
                    Text("Primary Destinations")
                    Spacer()
                    Button("Reset") { showingResetConfirmation = true }
                        .font(.caption.weight(.semibold))
                }
            } footer: {
                Text(
                    "Today, Games, Apps, Signer, and Search stay in this fixed order. Other destinations "
                        + "remain available through contextual actions; optional destinations and legacy "
                        + "fallback order can still be configured here."
                )
            }
            .id("general.tabs")
        }
        .environment(\.editMode, $editMode)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Reorder") {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                }
                .accessibilityLabel(editMode.isEditing ? "Finish tab reordering" : "Reorder tabs")
            }
        }
        .confirmationDialog("Reset navigation?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
            Button("Reset Navigation", role: .destructive) { router.resetNavigation() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Restore the five storefront tabs in their required order, show the default destinations, "
                    + "and launch on Today."
            )
        }
    }

    private func navigationRow(_ tab: AppTab, router: TabRouter) -> some View {
        HStack(spacing: 10) {
            Label(tab.title, systemImage: tab.symbol)
                .labelStyle(.titleAndIcon)
            Spacer(minLength: 4)
            if router.pinnedTabs.contains(tab) {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Pinned")
            }
            Toggle(
                "Show \(tab.title) in tabs",
                isOn: Binding(
                    get: { !router.hiddenTabs.contains(tab) },
                    set: { router.setVisible($0, for: tab) }
                )
            )
            .labelsHidden()
            .accessibilityLabel("Show \(tab.title) in tabs")
            .disabled(TabRouter.defaultVisible.contains(tab))
            if !TabRouter.defaultVisible.contains(tab) {
                Menu {
                    Toggle(
                        "Pin to navigation top",
                        isOn: Binding(
                            get: { router.pinnedTabs.contains(tab) },
                            set: { router.setPinned($0, for: tab) }
                        )
                    )
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Configure \(tab.title) tab")
            }
        }
        .moveDisabled(TabRouter.defaultVisible.contains(tab))
        .contentShape(Rectangle())
    }
}
