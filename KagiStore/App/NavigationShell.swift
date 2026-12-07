// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import SwiftData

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
                    if tab == .settings {
                        ShellSettingsView(router: router)
                    } else if tab == .discover {
                        DiscoverView(container: container)
                    } else {
                        ShellSectionView(tab: tab)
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

private struct ShellSectionView: View {
    let tab: AppTab
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredLibraryApp.name) private var apps: [StoredLibraryApp]
    @Query(sort: \StoredTweak.name) private var tweaks: [StoredTweak]
    @Query(sort: \StoredCertificate.name) private var certificates: [StoredCertificate]

    var body: some View {
        List {
            switch tab {
            case .discover:
                if sources.isEmpty { StatusCardView(title: "No sources", detail: "Added repositories will appear here.") }
                ForEach(sources) { source in Text(source.name) }
            case .library:
                if apps.isEmpty { StatusCardView(title: "Library is empty", detail: "Downloaded applications will appear here.") }
                ForEach(apps) { app in Text(app.name) }
            case .tweaks:
                if tweaks.isEmpty { StatusCardView(title: "No tweaks", detail: "Imported tweaks will appear here.") }
                ForEach(tweaks) { tweak in Text(tweak.name) }
            case .certificates:
                if certificates.isEmpty { StatusCardView(title: "No certificates", detail: "Imported certificates will appear here.") }
                ForEach(certificates) { certificate in Text(certificate.name) }
            case .toolbox:
                StatusCardView(title: "Toolbox", detail: "Transfer and storage tools will appear here.")
            case .settings:
                EmptyView()
            }
        }
        .navigationTitle(tab.title)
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
