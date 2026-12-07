// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Hardware-keyboard commands for iPad and Mac Catalyst.
///
/// Commands are gated on the tab actually being visible so shortcuts never navigate
/// to a hidden screen.
struct KeyboardShortcutHandler: Commands {
    let container: AppContainer

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import IPA…") {
                container.tabs.selection = .library
            }
            .keyboardShortcut("o", modifiers: [.command])
        }

        CommandMenu("Go") {
            ForEach(Array(AppTab.allCases.enumerated()), id: \.element.id) { index, tab in
                Button(tab.title) {
                    if container.tabs.visibleTabs.contains(tab) {
                        container.tabs.selection = tab
                    } else {
                        container.tabs.setVisible(tab, true)
                        container.tabs.selection = tab
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(min(index + 1, 9))")), modifiers: [.command])
                .disabled(tab != .settings && container.tabs.selection == tab)
            }
        }

        CommandMenu("Library") {
            Button("Check for Updates") {
                container.tabs.selection = .updates
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])

            Button("Open Downloads") {
                container.tabs.selection = .downloads
            }
            .keyboardShortcut("d", modifiers: [.command, .option])

            Divider()

            Button("Check Certificate Health") {
                Task { try? await container.performAutomation(.checkCertificateHealth) }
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
                container.tabs.selection = .settings
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            #endif
        }
    }
}
