import SwiftUI

/// Type ramp shared by every screen.
enum AppTypography {
    static let screenTitle = Font.largeTitle.weight(.bold)
    static let sectionTitle = Font.title3.weight(.semibold)
    static let rowTitle = Font.body.weight(.medium)
    static let caption = Font.footnote
    static let mono = Font.system(.footnote, design: .monospaced)
}
