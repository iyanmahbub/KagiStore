// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import Storage
import SwiftUI

struct TweakSelectionSection: View {
    let tweaks: [StoredTweak]
    @Binding var selectedTweakIDs: Set<UUID>

    var body: some View {
        Section("Tweak Injector (\(selectedTweakIDs.count) Selected)") {
            if tweaks.isEmpty {
                Text("Import tweaks in the Tweaks tab to inject them during signing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tweaks) { tweak in
                    Toggle(isOn: Binding(
                        get: { selectedTweakIDs.contains(tweak.id) },
                        set: { enabled in
                            if enabled {
                                selectedTweakIDs.insert(tweak.id)
                            } else {
                                selectedTweakIDs.remove(tweak.id)
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tweak.name)
                            Text(".\(tweak.kindRaw)\(tweak.requiresSubstrateLoader ? " · Auto-injects ElleKit" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}
