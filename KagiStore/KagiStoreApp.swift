import SwiftUI
import KagiStoreKit

@main
struct KagiStoreApp: App {
    // The shared instance keeps Shortcuts and the UI on the same services.
    @StateObject private var environment = AppEnvironment.shared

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
                .preferredColorScheme(environment.settingsStore.configuration.appearance.colorScheme)
                .onOpenURL { url in
                    environment.handleDeepLink(url)
                }
                .task {
                    await environment.bootstrap()
                }
        }
    }
}
