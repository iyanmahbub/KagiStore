//
//  GPXRoute.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A location point with an optional time offset.
public struct RoutePoint: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    /// Seconds from the start of the route; computed when the file does
    /// not carry explicit times.
    public let offset: TimeInterval

    public init(latitude: Double, longitude: Double, offset: TimeInterval) {
        self.latitude = latitude
        self.longitude = longitude
        self.offset = offset
    }
}

/// A GPX track KagiStore can preview locally. This model does not provide
/// an operating-system location override or inject coordinates into another app.
public struct GPXRoute: Equatable, Sendable {
    /// Bounds untrusted route documents before XML parsing.
    public static let maximumInputBytes = 8 * 1_024 * 1_024
    /// Prevents a small but pathological route from exhausting memory and UI time.
    public static let maximumPointCount = 100_000
    public static let maximumNameCharacters = 256

    public let name: String
    public let points: [RoutePoint]

    public init(name: String, points: [RoutePoint]) {
        self.name = name
        self.points = points
    }

    public var duration: TimeInterval {
        points.last?.offset ?? 0
    }

    public var coordinateCount: Int { points.count }

    /// Parses a GPX 1.0 or 1.1 document.
    ///
    /// Reads every `<trkpt>` (and `<wpt>`) with its latitude/longitude. When
    /// `<time>` elements are present their deltas become offsets; otherwise
    /// points are spaced evenly at one second per step so playback has a
    /// defined pace.
    public static func parse(_ data: Data, defaultName: String = "Route") throws -> GPXRoute {
        // XMLDocument/XMLElement are macOS-only; XMLParser (SAX) exists on
        // every platform KagiStore targets, so parsing walks the document
        // with a collector instead of an XPath tree.
        guard data.count <= maximumInputBytes else {
            throw StoreError.decodingFailed("route file exceeds the 8 MiB limit")
        }
        let collector = GPXRouteCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        let parsedOK = parser.parse()
        // Sever the unowned delegate before local lifetimes end: the parser
        // can outlive the collector through an autorelease pool and trap on
        // the dangling reference during later teardown.
        parser.delegate = nil
        guard parsedOK else {
            throw StoreError.decodingFailed("not XML")
        }
        guard collector.rootElementName == "gpx" else {
            throw StoreError.decodingFailed("root element must be gpx")
        }
        guard !collector.invalidCoordinate else {
            throw StoreError.decodingFailed("route contains an invalid latitude or longitude")
        }
        guard !collector.exceededPointLimit else {
            throw StoreError.decodingFailed("route exceeds the 100,000 point limit")
        }

        var name = defaultName
        if let routeName = collector.routeName, !routeName.isEmpty {
            name = String(routeName.prefix(maximumNameCharacters))
        }

        let rawPoints = collector.rawPoints
        guard !rawPoints.isEmpty else {
            throw StoreError.decodingFailed("route has no points")
        }

        var points: [RoutePoint] = []
        if let firstTime = rawPoints.first?.time, rawPoints.allSatisfy({ $0.time != nil }) {
            guard rawPoints.compactMap(\.time).isMonotonicallyNondecreasing else {
                throw StoreError.decodingFailed("route timestamps must be in document order")
            }
            let start = firstTime
            for raw in rawPoints {
                let offset = raw.time?.timeIntervalSince(start) ?? 0
                points.append(
                    RoutePoint(
                        latitude: raw.lat, longitude: raw.lon,
                        offset: max(0, offset)))
            }
        } else {
            for (index, raw) in rawPoints.enumerated() {
                points.append(
                    RoutePoint(
                        latitude: raw.lat, longitude: raw.lon,
                        offset: TimeInterval(index)))
            }
        }

        return GPXRoute(name: name, points: points)
    }

    /// Parses a route from disk.
    public static func parse(contentsOf url: URL) throws -> GPXRoute {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size > 0, size <= maximumInputBytes
        else { throw StoreError.decodingFailed("route file is not a safe regular file or exceeds the 8 MiB limit") }
        return try parse(Data(contentsOf: url), defaultName: url.deletingPathExtension().lastPathComponent)
    }

    /// The point that should be active at `elapsed` seconds into playback,
    /// clamped to the route's ends.
    public func point(at elapsed: TimeInterval) -> RoutePoint? {
        guard let first = points.first else { return nil }
        guard elapsed >= first.offset else { return first }
        guard let lastPoint = points.last else { return nil }
        guard elapsed < lastPoint.offset else { return lastPoint }

        var low = 0
        var high = points.count - 1
        while low + 1 < high {
            let mid = (low + high) / 2
            if points[mid].offset <= elapsed {
                low = mid
            } else {
                high = mid
            }
        }
        let start = points[low]
        let end = points[high]
        let span = end.offset - start.offset
        guard span > 0 else { return start }
        let t = (elapsed - start.offset) / span
        return RoutePoint(
            latitude: start.latitude + (end.latitude - start.latitude) * t,
            longitude: start.longitude + (end.longitude - start.longitude) * t,
            offset: elapsed
        )
    }

    /// Exports the route back to GPX, preserving point order and offsets.
    public func gpxData() -> Data {
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"KagiStore\" xmlns=\"http://www.topografix.com/GPX/1/1\">",
            "  <trk><name>\(escape(name))</name><trkseg>",
        ]
        let start = Date()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        for point in points {
            let time = start.addingTimeInterval(point.offset)
            lines.append(
                String(
                    format: "    <trkpt lat=\"%.6f\" lon=\"%.6f\"><time>%@</time></trkpt>",
                    point.latitude, point.longitude,
                    formatter.string(from: time)))
        }
        lines.append("  </trkseg></trk></gpx>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Local playback state: which route is loaded and where the preview
/// currently sits.
public struct LocationPlaybackState: Equatable, Sendable {
    public let route: GPXRoute
    public let elapsed: TimeInterval
    public let isPlaying: Bool

    public init(
        route: GPXRoute, elapsed: TimeInterval = 0,
        isPlaying: Bool = false
    ) {
        self.route = route
        self.elapsed = elapsed
        self.isPlaying = isPlaying
    }

    public var currentPoint: RoutePoint? {
        route.point(at: elapsed)
    }

    /// Advances playback by `delta`, stopping at the end.
    public func advanced(by delta: TimeInterval) -> LocationPlaybackState {
        let next = min(elapsed + delta, route.duration)
        return LocationPlaybackState(
            route: route, elapsed: next,
            isPlaying: next < route.duration)
    }
}

private extension Array where Element == Date {
    var isMonotonicallyNondecreasing: Bool {
        guard count > 1 else { return true }
        for index in 1..<count where self[index] < self[index - 1] {
            return false
        }
        return true
    }
}

/// SAX walk over a GPX document: keeps the first `<name>` and every
/// `<trkpt>`/`<wpt>` with its optional first `<time>`, in document order.
private final class GPXRouteCollector: NSObject, XMLParserDelegate {
    var rootElementName: String?
    var invalidCoordinate = false
    var exceededPointLimit = false
    var routeName: String?
    var rawPoints: [(lat: Double, lon: Double, time: Date?)] = []

    private var nameSeen = false
    private var capturingName = false
    private var nameBuffer = ""
    private var insidePoint = false
    private var pointLat: Double?
    private var pointLon: Double?
    private var pointTime: Date?
    private var capturingTime = false
    private var timeBuffer = ""

    func parser(
        _ parser: XMLParser, didStartElement elementName: String,
        namespaceURI: String?, qualifiedName qualifiedName: String?,
        attributes attributeDict: [String: String]
    ) {
        if rootElementName == nil { rootElementName = elementName }
        switch elementName {
        case "name" where !nameSeen:
            nameSeen = true
            capturingName = true
            nameBuffer = ""
        case "trkpt", "wpt":
            insidePoint = true
            pointLat = attributeDict["lat"].flatMap(Double.init)
            pointLon = attributeDict["lon"].flatMap(Double.init)
            pointTime = nil
            if let latitude = pointLat, let longitude = pointLon {
                if !latitude.isFinite || !longitude.isFinite
                    || !(-90...90).contains(latitude)
                    || !(-180...180).contains(longitude)
                {
                    invalidCoordinate = true
                }
            } else {
                invalidCoordinate = true
            }
        case "time" where insidePoint && pointTime == nil:
            capturingTime = true
            timeBuffer = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturingName { nameBuffer += string }
        if capturingTime { timeBuffer += string }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String,
        namespaceURI: String?, qualifiedName qualifiedName: String?
    ) {
        switch elementName {
        case "name" where capturingName:
            capturingName = false
            if !nameBuffer.isEmpty {
                routeName = nameBuffer
            }
        case "trkpt",
            "wpt" where insidePoint:
            insidePoint = false
            if let lat = pointLat, let lon = pointLon,
                !invalidCoordinate, !exceededPointLimit
            {
                if rawPoints.count >= GPXRoute.maximumPointCount {
                    exceededPointLimit = true
                } else {
                    rawPoints.append((lat: lat, lon: lon, time: pointTime))
                }
            }
            pointLat = nil
            pointLon = nil
            pointTime = nil
        case "time" where capturingTime:
            capturingTime = false
            pointTime = Self.parseTime(timeBuffer)
        default:
            break
        }
    }

    private static func parseTime(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
            ?? {
                formatter.formatOptions = [.withInternetDateTime]
                return formatter.date(from: text)
            }()
    }
}
