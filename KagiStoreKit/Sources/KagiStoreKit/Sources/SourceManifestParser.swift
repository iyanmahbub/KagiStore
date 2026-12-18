import Foundation

/// Parses the canonical KagiStore source manifest.
///
/// The manifest is the JSON shape used by mainstream on-device storefronts:
/// a source object with `name`, `identifier`, `apps[]`, and optional `news[]`.
/// Parsing is deliberately lenient about optional metadata and strict about
/// the two things the rest of the pipeline depends on — a feed URL and app
/// entries that carry a bundle identifier and at least one version.
public struct SourceManifestParser: Sendable {
    /// Decoder preconfigured for the formats feeds actually publish.
    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: raw) { return date }
            iso.formatOptions = [.withInternetDateTime]
            if let date = iso.date(from: raw) { return date }
            // Some feeds use plain `yyyy-MM-dd`.
            let plain = DateFormatter()
            plain.dateFormat = "yyyy-MM-dd"
            plain.locale = Locale(identifier: "en_US_POSIX")
            plain.timeZone = TimeZone(secondsFromGMT: 0)
            if let date = plain.date(from: raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized date format: \(raw)")
        }
        return decoder
    }

    /// Parses manifest bytes that came from `feedURL`.
    ///
    /// The feed's own `id` field is ignored when it disagrees with the URL
    /// the record was fetched from: the URL is the source's identity, which
    /// keeps re-added feeds from duplicating.
    public func parse(_ data: Data, feedURL: URL) throws -> AppSource {
        let decoded: AppSource
        do {
            decoded = try Self.makeDecoder().decode(AppSource.self, from: data)
        } catch let error as DecodingError {
            throw StoreError.decodingFailed(Self.describe(error))
        } catch {
            throw StoreError.decodingFailed(error.localizedDescription)
        }
        return AppSource(id: feedURL,
                         name: decoded.name,
                         identifier: decoded.identifier,
                         sourceDescription: decoded.sourceDescription,
                         iconURL: decoded.iconURL,
                         apps: decoded.apps,
                         news: decoded.news)
    }

    /// Parses manifest bytes when the feed URL is already known from context.
    public func parse(_ data: Data) throws -> AppSource {
        try parse(data, feedURL: URL(string: "about:blank")!)
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let path):
            return "missing key '\(key.stringValue)' at \(path.map { $0.stringValue }.joined(separator: "."))"
        case .typeMismatch(_, let path),
             .valueNotFound(_, let path),
             .dataCorrupted(let path):
            return "malformed value at \(path.map { $0.stringValue }.joined(separator: "."))"
        }
    }
}
