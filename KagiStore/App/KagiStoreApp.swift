import SwiftUI

@main
struct KagiStoreApp: App {
    private let configuration = AppConfiguration()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 8) {
                Text(configuration.displayName).font(.title)
                Text(configuration.version)
                Text(configuration.environmentName)
            }
        }
    }
}
