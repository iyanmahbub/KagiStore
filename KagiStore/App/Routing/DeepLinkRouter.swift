import Foundation
import KagiStoreKit

/// A destination the app can be asked to show.
enum AppRoute: Hashable {
    case discover
    case appDetail(bundleIdentifier: String)
    case sources
    case library
    case downloads
    case certificates
    case tools
    case pairing
    case jit
    case location
    case settings
    case loopback

    var debugName: String {
        switch self {
        case .discover: return "discover"
        case .appDetail(let id): return "app/\(id)"
        case .sources: return "sources"
        case .library: return "library"
        case .downloads: return "downloads"
        case .certificates: return "certificates"
        case .tools: return "tools"
        case .pairing: return "pairing"
        case .jit: return "jit"
        case .location: return "location"
        case .settings: return "settings"
        case .loopback: return "loopback"
        }
    }
}

/// Parses `kagistore://` deep links.
///
/// Supported forms:
/// - `kagistore://install?url=<encoded https IPA link>`
/// - `kagistore://source?url=<encoded feed URL>`
/// - `kagistore://app?id=<bundle identifier>`
/// - `kagistore://library`, `kagistore://refresh`, `kagistore://pair`,
///   `kagistore://jit`, `kagistore://certificate`, `kagistore://settings`,
///   `kagistore://diagnostics`
/// - `kagistore://import?tickets=<ids>&link=<encoded https URL>` —
///   payloads the share extension staged in the app group inbox.
enum DeepLinkRouter {
    static let scheme = "kagistore"

    /// What the link asked the app to do.
    enum Action: Equatable {
        case installRemote(URL)
        case addSource(URL)
        case openApp(String)
        case refresh
        case route(AppRoute)
        /// Raw certificate payload handoff (base64 `.p12` plus password).
        case certificate(data: Data, password: String)
        /// Files staged by the share extension, plus an optional link
        /// that arrived as text or a web URL.
        case importStaged(tickets: [String], link: URL?)
    }

    static func action(from url: URL) -> Action? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.lowercased() ?? ""
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func query(_ name: String) -> String? {
            components?.queryItems?.first { $0.name == name }?.value
        }

        switch host {
        case "install":
            guard let raw = query("url"), let target = URL(string: raw),
                  let scheme = target.scheme?.lowercased(),
                  scheme == "https" || scheme == "http" else { return nil }
            return .installRemote(target)

        case "source", "addsource":
            guard let raw = query("url"), let target = URL(string: raw),
                  target.scheme?.lowercased() == "https" else { return nil }
            return .addSource(target)

        case "app":
            guard let identifier = query("id"), !identifier.isEmpty else { return nil }
            return .openApp(identifier)

        case "refresh":
            return .refresh

        case "certificate":
            guard let raw = query("data"), let data = Data(base64Encoded: raw) else {
                return nil
            }
            return .certificate(data: data, password: query("password") ?? "")
        case "library": return .route(.library)
        case "sources": return .route(.sources)
        case "downloads": return .route(.downloads)
        case "certificates", "certificate-import": return .route(.certificates)
        case "pair", "pairing": return .route(.pairing)
        case "jit": return .route(.jit)
        case "location": return .route(.location)
        case "settings", "diagnostics": return .route(.settings)

        case "import":
            let tickets = (query("tickets")?.split(separator: ",")
                .map(String.init)) ?? query("ticket").map { [$0] } ?? []
            let link = query("link").flatMap(URL.init(string:)).flatMap { target in
                let scheme = target.scheme?.lowercased()
                return (scheme == "https" || scheme == "http") ? target : nil
            }
            guard !tickets.isEmpty || link != nil else { return nil }
            return .importStaged(tickets: tickets, link: link)
        case "loopback", "vpn": return .route(.loopback)
        default: return nil
        }
    }

    static func route(from url: URL) -> AppRoute? {
        switch action(from: url) {
        case .openApp(let identifier):
            return .appDetail(bundleIdentifier: identifier)
        case .route(let route):
            return route
        case .installRemote, .addSource, .refresh, .certificate:
            // These mutate state rather than navigate; the environment
            // routes them to the right store and then shows a sensible
            // destination.
            return .discover
        case .importStaged:
            return .library
        case nil:
            return nil
        }
    }
}
