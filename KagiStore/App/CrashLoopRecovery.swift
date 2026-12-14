// Copyright (c) KagiStore. All rights reserved.

import Foundation

@MainActor
enum CrashLoopRecovery {
    private static let launchCountKey = "appLaunchesBeforeStable"

    static func beginLaunch() -> Int {
        let defaults = UserDefaults.standard
        let count = min(defaults.integer(forKey: launchCountKey) + 1, 100)
        defaults.set(count, forKey: launchCountKey)
        return count
    }

    static func recordStableLaunch() {
        UserDefaults.standard.removeObject(forKey: launchCountKey)
    }

    static func clearRecoveryState() {
        recordStableLaunch()
    }
}
