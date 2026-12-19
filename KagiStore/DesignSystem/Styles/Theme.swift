import SwiftUI
import KagiStoreKit

/// Colors, gradients, and type helpers shared by every screen.
enum Theme {
    /// Brand accent — a deep electric blue that reads on light and dark.
    static let accent = Color(red: 0.29, green: 0.36, blue: 0.95)
    static let accentSoft = Color(red: 0.45, green: 0.52, blue: 1.0)

    /// Status colors used across library rows and cards.
    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red

    /// Background gradient behind grouped content.
    static var background: some View {
        LinearGradient(
            colors: [Color(.systemBackground), accent.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    /// Card surface that adapts to the system scheme.
    static var cardBackground: Color {
        Color(.secondarySystemGroupedBackground)
    }

    static var groupedBackground: Color {
        Color(.systemGroupedBackground)
    }

    /// Formats byte counts the way the rest of the system does.
    static func byteCount(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes,
                                         countStyle: .file)
    }

    /// Formats a date for list rows: time today, date otherwise.
    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter.string(from: date)
    }

    /// "in 3 days", "expired", or "today" for expiry labels.
    static func relativeExpiry(_ date: Date?) -> String {
        guard let date else { return "no profile" }
        let days = ExpiryCalculator.daysRemaining(until: date)
        if date <= Date() { return "expired" }
        if days == 0 { return "expires today" }
        if days == 1 { return "expires tomorrow" }
        return "expires in \(days) days"
    }
}

extension View {
    /// Standard grouped screen container with the brand backdrop.
    func screenBackground() -> some View {
        background(Theme.background)
    }

    /// Standard card styling for rows and panels.
    func cardStyle() -> some View {
        padding(12)
            .background(Theme.cardBackground,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
