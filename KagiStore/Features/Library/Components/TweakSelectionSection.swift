// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage
import SwiftUI

struct TweakSelectionSection: View {
    let tweaks: [StoredTweak]
    @Binding var selectedTweakIDs: Set<UUID>
    @Binding var enableElleKit: Bool

    var body: some View {
        Section {
            Text(
                "Auto detects package requirements. Modern (ElleKit) and Classic (Substrate) "
                    + "compatibility is preserved during injection."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle(isOn: $enableElleKit) {
                Label("ElleKit runtime", systemImage: "gearshape.2.fill")
            }
            Text(enableElleKit
                ? "ElleKit is included only when a selected tweak requires it."
                : "Tweaks that require ElleKit will be skipped for this signing run.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                            Text(
                                ".\(tweak.kindRaw) · "
                                    + (tweak.requiresSubstrateLoader ? "Modern (ElleKit)" : "Auto-detected")
                            )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { Text("Tweak Runtime & Injector (\(selectedTweakIDs.count) Selected)") }
    }
}
