// Copyright (c) KagiStore. All rights reserved.

public enum LaunchStabilityPolicy {
    public static let stableLaunchDurationSeconds = 5
    public static let recoveryThreshold = 2

    public static func requiresRecovery(consecutiveUnstableLaunches: Int) -> Bool {
        consecutiveUnstableLaunches >= recoveryThreshold
    }
}
