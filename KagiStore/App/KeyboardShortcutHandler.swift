// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Hardware-keyboard commands for iPad and Mac Catalyst.
struct KeyboardShortcutHandler: Commands {
    let container: AppContainer

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import IPA…") {
                container.tabs.requestLibraryImport()
            }
            .keyboardShortcut("n", modifiers: [.command])
        }

        CommandMenu("Go") {
            ForEach(Array(container.tabs.visibleTabs.enumerated()), id: \.element.id) { index, tab in
                Button(tab.title) { container.tabs.select(tab) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command])
                    .disabled(container.tabs.selection == tab)
            }

            Divider()

            Button("Search") { container.tabs.toggleSearch() }
                .keyboardShortcut("f", modifiers: [.command])
            Button("Close Search") { container.tabs.dismissSearch() }
                .keyboardShortcut(.cancelAction)
                .disabled(!container.tabs.searchPresented)
            Button("Command Palette") { container.tabs.commandPalettePresented = true }
                .keyboardShortcut("k", modifiers: [.command])
            Button("Settings") { container.tabs.settingsPresented = true }
                .keyboardShortcut(",", modifiers: [.command])
        }

        CommandMenu("Library") {
            Button("Open Downloads") { container.tabs.downloadsPresented = true }
                .keyboardShortcut("d", modifiers: [.command, .option])

            Divider()

            Button("Check Certificate Health") {
                Task { try? await container.performAutomation(.listCertificateHealth) }
            }
            .keyboardShortcut("r", modifiers: [.command])

            Button("Resume Interrupted Downloads") {
                container.downloads.resumeInterruptedDownloads()
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }

        CommandGroup(after: .sidebar) {
            #if DEBUG || STAGING
            Button("Developer Menu") {
                container.tabs.settingsPresented = true
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            #endif
        }
    }
}
