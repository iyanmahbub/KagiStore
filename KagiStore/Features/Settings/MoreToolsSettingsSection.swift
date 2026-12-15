// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Keeps secondary workflows reachable without crowding the four primary destinations.
struct MoreToolsSettingsSection: View {
    let container: AppContainer

    var body: some View {
        Section {
            NavigationLink {
                GamesView(container: container)
            } label: {
                Label("Games, Pairing & JIT", systemImage: "gamecontroller")
            }
            NavigationLink {
                StudioView(container: container)
            } label: {
                Label("App Studio", systemImage: "slider.horizontal.3")
            }
            NavigationLink {
                GPXLocationSimulatorView(container: container)
            } label: {
                Label("GPX Location Simulator", systemImage: "map")
            }
            NavigationLink {
                FilesView(container: container)
            } label: {
                Label("Files & Transfer", systemImage: "folder")
            }
            NavigationLink {
                UpdatesView(container: container)
            } label: {
                Label("Updates", systemImage: "arrow.triangle.2.circlepath")
            }
            NavigationLink {
                SourcesRootView(container: container)
            } label: {
                Label("Sources & News", systemImage: "antenna.radiowaves.left.and.right")
            }
        } header: {
            Text("More Tools")
        }
        .id("general.tools")
    }
}
