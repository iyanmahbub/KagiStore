import SwiftUI
import KagiStoreKit

@main
struct KagiStoreApp: App {
    // The shared instance keeps Shortcuts and the UI on the same services.
    @StateObject private var environment = AppEnvironment.shared
    // The theme system's persistence; observing it re-renders the root
    // whenever a theme, tint, font, or motion choice changes.
    @StateObject private var appearance = AppearanceStore.shared

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(environment)
                .environmentObject(environment.sourceStore)
                .environmentObject(environment.libraryStore)
                .environmentObject(environment.downloadStore)
                .environmentObject(environment.signingStore)
                .environmentObject(environment.settingsStore)
                .environmentObject(environment.packageOptionsStore)
                .environmentObject(appearance)
                .preferredColorScheme(appearance.effectiveColorScheme)
                .onOpenURL { url in
                    environment.handleDeepLink(url)
                }
                .task {
                    await environment.bootstrap()
                }
        }
    }
}
