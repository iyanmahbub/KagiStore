// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Search stays layered over the selected root so dismissing it restores that tab's exact view state.
struct KagiSearchOverlay: View {
    let container: AppContainer
    let reduceMotion: Bool

    var body: some View {
        NavigationStack {
            SearchView(container: container)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { container.tabs.dismissSearch() }
                            .keyboardShortcut(.cancelAction)
                            .accessibilityHint("Closes Search and returns to the current tab.")
                    }
                }
        }
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityAddTraits(.isModal)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}
