// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Controls launch destination, tab visibility, pinning, and persistent drag order.
struct NavigationPreferencesSection: View {
    let router: TabRouter

    @AppStorage("defaultLaunchTab") private var launchTab = AppTab.home.rawValue
    @AppStorage("floatingActionDestination")
    private var floatingActionRawValue = FloatingActionDestination.search.rawValue
    @AppStorage("useIPadSidebarLayout") private var useIPadSidebarLayout = true
    @State private var editMode: EditMode = .inactive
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
                Toggle("Use iPad sidebar layout", isOn: $useIPadSidebarLayout)
                Text(
                    "Search remains available as a sheet if hidden. The bottom-right action is shown "
                        + "on the iOS 17 navigation bar."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .id("general.navigation")

            Section {
                ForEach(router.tabOrder) { tab in
                    navigationRow(tab, router: router)
                }
                .onMove { source, destination in
                    withAnimation(.snappy) {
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
                    "Show or hide Discover, Library, Home, Certificates, Search, Studio, and Updates. "
                        + "Tap Reorder, then drag the handles to change their order. Search can be reordered too."
                )
            }
            .id("general.tabs")
        }
        .environment(\.editMode, $editMode)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Reorder") {
                    withAnimation(.snappy) {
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
            Text("Restore the five default destinations, show the default tabs, and launch on Home.")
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
            if tab != .search {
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
        .contentShape(Rectangle())
    }
}
