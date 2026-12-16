// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Launch, import, and Library presentation preferences that are applied by their owning features.
struct GeneralPreferencesSection: View {
    let container: AppContainer

    @AppStorage(ClipboardWatcher.enabledKey) private var clipboardSuggestionsEnabled = false
    @AppStorage("libraryFileLayout") private var libraryFileLayout = LibraryFileLayout.list.rawValue

    var body: some View {
        Section {
            Toggle("Clipboard .ipa Prompt", isOn: $clipboardSuggestionsEnabled)
                .onChange(of: clipboardSuggestionsEnabled) { _, enabled in
                    container.clipboardWatcher.setEnabled(enabled)
                }
            SettingsOSSettingsLinkRow(title: "Open Settings", detail: "Manage this app in iOS Settings", symbol: "gearshape")
            SettingsWorkflowPastePermissionRow()
            Text(
                "When enabled, KagiStore detects probable web URLs before reading a pasteboard value. "
                    + "Only direct IPA links are offered, and no transfer starts until you accept the prompt."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Import & Clipboard") }
        .id("general.import")

        Section {
            Picker("File browser layout", selection: $libraryFileLayout) {
                Text("List").tag(LibraryFileLayout.list.rawValue)
                Text("Grid").tag(LibraryFileLayout.grid.rawValue)
            }
            .pickerStyle(.segmented)
            Text("The selected layout is also used the next time you open the Library file browser.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Library Presentation") }
        .id("general.library")
    }
}
