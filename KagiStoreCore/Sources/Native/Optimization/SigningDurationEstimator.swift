// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Stable, byte-size-based estimate for the local signing pipeline.
public enum SigningDurationEstimator {
    private static let baseSeconds = 12
    private static let bytesPerStep: UInt64 = 5 * 1_024 * 1_024
    private static let secondsPerStep = 4
    private static let maximumSeconds = 3_600

    /// Estimates elapsed time using fixed 5 MiB work units; equal byte counts always yield equal results.
    public static func estimateSeconds(forByteCount byteCount: UInt64) -> Int {
        let wholeUnits = byteCount / bytesPerStep
        let extraUnit: UInt64 = byteCount.isMultiple(of: bytesPerStep) ? 0 : 1
        let unitCount = min(wholeUnits + extraUnit, UInt64((maximumSeconds - baseSeconds) / secondsPerStep))
        return baseSeconds + Int(unitCount) * secondsPerStep
    }

    public static func displayEstimate(forByteCount byteCount: UInt64) -> String {
        let totalSeconds = estimateSeconds(forByteCount: byteCount)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes == 0 {
            return "About \(seconds) seconds"
        }
        let minuteLabel = minutes == 1 ? "minute" : "minutes"
        guard seconds > 0 else { return "About \(minutes) \(minuteLabel)" }
        return "About \(minutes) \(minuteLabel) \(seconds) seconds"
    }
}
