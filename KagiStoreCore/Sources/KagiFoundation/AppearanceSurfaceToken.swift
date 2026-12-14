// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Platform-neutral resolved RGB surface value used by UI themes and tests.
public enum AppearanceSurfaceToken {
    public struct RGB: Sendable, Equatable {
        public let red: Double
        public let green: Double
        public let blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public static func primarySurface(pureBlack: Bool, darkMode: Bool) -> RGB? {
        pureBlack && darkMode ? RGB(red: 0, green: 0, blue: 0) : nil
    }
}
