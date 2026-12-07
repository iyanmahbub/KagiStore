// Copyright (c) KagiStore. All rights reserved.

import SwiftData
import SwiftUI

struct NavigationShell: View {
    let container: AppContainer
    @AppStorage("accentColor") private var accent = "blue"
    @State private var showingDebug = false

    private var accentColor: Color {
        switch accent {
        case "purple": .purple
        case "green": .green
        case "orange": .orange
        default: .blue
        }
    }

    var body: some View {
        @Bindable var router = container.tabs
        TabView(selection: $router.selection) {
            ForEach(router.visibleTabs) { tab in
                NavigationStack {
                    switch tab {
                    case .discover:
                        DiscoverView(container: container)
                    case .library:
                        LibraryView(container: container)
                    case .tweaks:
                        TweaksView(container: container)
                    case .certificates:
                        CertificatesView(container: container)
                    case .toolbox:
                        ShellToolboxPlaceholderView()
                    case .settings:
                        ShellSettingsView(router: router)
                    }
                }
                .tabItem { Label(tab.title, systemImage: tab.symbol) }
                .tag(tab)
            }
        }
        .tint(accentColor)
        #if DEBUG || STAGING
        .background(ShakeDetector { showingDebug = true })
        .sheet(isPresented: $showingDebug) { DebugMenuView() }
        #endif
    }
}

private struct ShellToolboxPlaceholderView: View {
    var body: some View {
        List {
            StatusCardView(title: "Toolbox", detail: "Transfer and storage tools will appear here.")
        }
        .navigationTitle(AppTab.toolbox.title)
    }
}

private struct ShellSettingsView: View {
    @Bindable var router: TabRouter
    @AppStorage("accentColor") private var accent = "blue"

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Accent", selection: $accent) {
                    Text("Blue").tag("blue")
                    Text("Purple").tag("purple")
                    Text("Green").tag("green")
                    Text("Orange").tag("orange")
                }
            }
            Section("Tabs") {
                ForEach(AppTab.allCases.filter { $0 != .settings }) { tab in
                    Toggle(tab.title, isOn: Binding(
                        get: { router.visibleTabs.contains(tab) },
                        set: { router.setVisible(tab, $0) }
                    ))
                }
            }
        }
        .navigationTitle("Settings")
    }
}
