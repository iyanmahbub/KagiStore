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

    public static func primarySurface(
        pureBlack: Bool,
        darkMode: Bool,
        reduceTransparency: Bool = false,
        increasedContrast: Bool = false
    ) -> RGB? {
        if pureBlack && darkMode { return RGB(red: 0, green: 0, blue: 0) }
        guard reduceTransparency || increasedContrast else { return nil }
        return darkMode
            ? RGB(red: 0.10, green: 0.10, blue: 0.12)
            : RGB(red: 0.96, green: 0.96, blue: 0.98)
    }
}
