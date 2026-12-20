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

/// A GPX track KagiStore can play back as a simulated location route.
public struct GPXRoute: Equatable, Sendable {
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
        guard let xml = try? XMLDocument(data: data) else {
            throw StoreError.decodingFailed("not XML")
        }
        guard let root = xml.rootElement() else {
            throw StoreError.decodingFailed("missing root element")
        }

        var name = defaultName
        if let nameElement = root.nodes(forXPath: "//*[local-name()='name']").first as? XMLElement,
           let text = nameElement.stringValue, !text.isEmpty {
            name = text
        }

        let pointNodes = root.nodes(forXPath: "//*[local-name()='trkpt' or local-name()='wpt']")
        var rawPoints: [(lat: Double, lon: Double, time: Date?)] = []
        for node in pointNodes {
            guard let element = node as? XMLElement,
                  let latText = element.attribute(forName: "lat")?.stringValue,
                  let lonText = element.attribute(forName: "lon")?.stringValue,
                  let lat = Double(latText), let lon = Double(lonText) else {
                continue
            }
            var time: Date?
            if let timeText = element.nodes(forXPath: ".//*[local-name()='time']").first?
                .stringValue {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                time = formatter.date(from: timeText)
                    ?? {
                        formatter.formatOptions = [.withInternetDateTime]
                        return formatter.date(from: timeText)
                    }()
            }
            rawPoints.append((lat, lon, time))
        }

        guard !rawPoints.isEmpty else {
            throw StoreError.decodingFailed("route has no points")
        }

        var points: [RoutePoint] = []
        if let firstTime = rawPoints.first?.time, rawPoints.allSatisfy({ $0.time != nil }) {
            let start = firstTime ?? Date()
            for raw in rawPoints {
                let offset = raw.time?.timeIntervalSince(start) ?? 0
                points.append(RoutePoint(latitude: raw.lat, longitude: raw.lon,
                                         offset: max(0, offset)))
            }
        } else {
            for (index, raw) in rawPoints.enumerated() {
                points.append(RoutePoint(latitude: raw.lat, longitude: raw.lon,
                                         offset: TimeInterval(index)))
            }
        }

        return GPXRoute(name: name, points: points)
    }

    /// Parses a route from disk.
    public static func parse(contentsOf url: URL) throws -> GPXRoute {
        try parse(Data(contentsOf: url), defaultName: url.deletingPathExtension().lastPathComponent)
    }

    /// The point that should be active at `elapsed` seconds into playback,
    /// clamped to the route's ends.
    public func point(at elapsed: TimeInterval) -> RoutePoint? {
        guard let first = points.first else { return nil }
        guard elapsed >= first.offset else { return first }
        guard let last = points.last, elapsed < last.offset else { return last }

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
        for point in points {
            let time = start.addingTimeInterval(point.offset)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            lines.append(String(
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

/// The location-spoofing session: which route is loaded and where playback
/// currently sits.
public struct LocationPlaybackState: Equatable, Sendable {
    public let route: GPXRoute
    public let elapsed: TimeInterval
    public let isPlaying: Bool

    public init(route: GPXRoute, elapsed: TimeInterval = 0,
                isPlaying: Bool = false) {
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
        return LocationPlaybackState(route: route, elapsed: next,
                                     isPlaying: next < route.duration)
    }
}
