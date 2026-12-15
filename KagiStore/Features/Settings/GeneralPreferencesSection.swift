// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Launch, import, and Library presentation preferences that are applied by their owning features.
struct GeneralPreferencesSection: View {
    let container: AppContainer

    @AppStorage(ClipboardWatcher.enabledKey) private var clipboardSuggestionsEnabled = false
    @AppStorage("libraryFileLayout") private var libraryFileLayout = LibraryFileLayout.list.rawValue

    var body: some View {
        Section("Import & Clipboard") {
            Toggle("Clipboard import suggestions", isOn: $clipboardSuggestionsEnabled)
                .onChange(of: clipboardSuggestionsEnabled) { _, enabled in
                    container.clipboardWatcher.setEnabled(enabled)
                }
            Text(
                "KagiStore inspects supported pasteboard types for repository, IPA, or pairing links. "
                    + "It reads a payload only after you choose the suggestion."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("general.import")

        Section("Library Presentation") {
            Picker("File browser layout", selection: $libraryFileLayout) {
                Text("List").tag(LibraryFileLayout.list.rawValue)
                Text("Grid").tag(LibraryFileLayout.grid.rawValue)
            }
            .pickerStyle(.segmented)
            Text("The selected layout is also used the next time you open the Library file browser.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("general.library")
    }
}
