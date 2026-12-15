// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Optional local-hour window for automatic install actions. End hour is exclusive.
public struct AutomaticInstallWindow: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var startHour: Int
    public var endHour: Int

    public init(isEnabled: Bool = false, startHour: Int = 23, endHour: Int = 5) {
        self.isEnabled = isEnabled
        self.startHour = startHour
        self.endHour = endHour
    }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return true }
        return Self.contains(hour: calendar.component(.hour, from: date), startHour: startHour, endHour: endHour)
    }

    public static func contains(hour: Int, startHour: Int, endHour: Int) -> Bool {
        guard (0..<24).contains(hour), (0..<24).contains(startHour), (0..<24).contains(endHour) else {
            return false
        }
        if startHour == endHour { return true }
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }
}
