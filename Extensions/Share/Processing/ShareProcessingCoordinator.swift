import Foundation

/// Validates staged share payloads and builds the handoff link the
/// host app claims. Pure URL/ticket logic — no extension APIs — so
/// the staging contract is testable outside the share UI.
enum ShareProcessingCoordinator {
    /// Builds `kagistore://import?tickets=…&link=…`; returns nil
    /// when there is nothing to hand off.
    static func deepLink(tickets: [String],
                         link: URL?) -> URL? {
        guard !tickets.isEmpty || link != nil else { return nil }
        var components = URLComponents()
        components.scheme = "kagistore"
        components.host = "import"
        var query: [URLQueryItem] = []
        if !tickets.isEmpty {
            query.append(URLQueryItem(name: "tickets",
                                      value: tickets.joined(separator: ",")))
        }
        if let link {
            query.append(URLQueryItem(name: "link",
                                      value: link.absoluteString))
        }
        components.queryItems = query
        return components.url
    }

    /// Web links travel in the URL itself; everything else must have
    /// gone through the file inbox first.
    static func isWebLink(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }
}
