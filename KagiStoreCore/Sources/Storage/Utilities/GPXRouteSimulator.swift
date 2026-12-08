// Copyright (c) KagiStore. All rights reserved.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// One validated coordinate from a GPX track or route.
public struct GPXRoutePoint: Codable, Equatable, Identifiable, Sendable {
    public let index: Int
    public let latitude: Double
    public let longitude: Double
    public let elevationMeters: Double?
    public let timestamp: Date?

    public var id: Int { index }

    public init(
        index: Int,
        latitude: Double,
        longitude: Double,
        elevationMeters: Double? = nil,
        timestamp: Date? = nil
    ) {
        self.index = index
        self.latitude = latitude
        self.longitude = longitude
        self.elevationMeters = elevationMeters
        self.timestamp = timestamp
    }
}

/// Parsed route data; coordinates remain local and are never sent to a service.
public struct GPXRoute: Codable, Equatable, Sendable {
    public let name: String
    public let points: [GPXRoutePoint]

    public init(name: String, points: [GPXRoutePoint]) {
        self.name = name
        self.points = points
    }

    public var distanceMeters: Double {
        zip(points, points.dropFirst()).reduce(0) { total, pair in
            total + GPXRouteSimulator.distance(from: pair.0, to: pair.1)
        }
    }
}

/// Parses GPX and produces interpolated in-app location samples for route playback.
///
/// This simulator does not change Core Location, other apps, or the device location service.
public enum GPXRouteSimulator {
    public enum RouteError: LocalizedError, Equatable {
        case malformedDocument
        case noValidCoordinates
        case tooFewPoints

        public var errorDescription: String? {
            switch self {
            case .malformedDocument: "The selected GPX file could not be parsed."
            case .noValidCoordinates: "The GPX file does not contain valid route coordinates."
            case .tooFewPoints: "A simulated route needs at least two valid coordinates."
            }
        }
    }

    private static let earthRadiusMeters = 6_371_000.0

    public static func parse(_ data: Data) throws -> GPXRoute {
        let parser = XMLParser(data: data)
        let delegate = GPXRouteXMLDelegate()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw RouteError.malformedDocument }
        guard !delegate.points.isEmpty else { throw RouteError.noValidCoordinates }
        guard delegate.points.count >= 2 else { throw RouteError.tooFewPoints }
        let points = delegate.points.enumerated().map { index, point in
            GPXRoutePoint(
                index: index,
                latitude: point.latitude,
                longitude: point.longitude,
                elevationMeters: point.elevationMeters,
                timestamp: point.timestamp
            )
        }
        return GPXRoute(name: delegate.routeName ?? "Imported GPX Route", points: points)
    }

    /// Returns the position at a normalized route progress in `0...1`, interpolated by distance.
    public static func location(in route: GPXRoute, progress: Double) -> GPXRoutePoint? {
        guard let first = route.points.first else { return nil }
        guard route.points.count > 1 else { return first }
        let segments = zip(route.points, route.points.dropFirst()).map { pair in
            (start: pair.0, end: pair.1, length: distance(from: pair.0, to: pair.1))
        }
        let totalDistance = segments.reduce(0) { $0 + $1.length }
        guard totalDistance > 0 else { return first }
        let targetDistance = min(max(progress, 0), 1) * totalDistance
        var traversed = 0.0

        for segment in segments {
            let segmentEnd = traversed + segment.length
            if targetDistance <= segmentEnd || segmentEnd == totalDistance {
                let fraction = min(max((targetDistance - traversed) / max(segment.length, 1), 0), 1)
                return interpolate(segment.start, segment.end, fraction: fraction)
            }
            traversed = segmentEnd
        }
        return route.points.last
    }

    static func distance(from start: GPXRoutePoint, to end: GPXRoutePoint) -> Double {
        let radians = Double.pi / 180
        let latitudeDelta = (end.latitude - start.latitude) * radians
        let longitudeDelta = (end.longitude - start.longitude) * radians
        let startLatitude = start.latitude * radians
        let endLatitude = end.latitude * radians
        let latitudeSine = sin(latitudeDelta / 2)
        let longitudeSine = sin(longitudeDelta / 2)
        let haversine = latitudeSine * latitudeSine
            + cos(startLatitude) * cos(endLatitude) * longitudeSine * longitudeSine
        return 2 * earthRadiusMeters * asin(min(1, sqrt(haversine)))
    }

    private static func interpolate(
        _ start: GPXRoutePoint,
        _ end: GPXRoutePoint,
        fraction: Double
    ) -> GPXRoutePoint {
        let elevation: Double?
        if let startElevation = start.elevationMeters, let endElevation = end.elevationMeters {
            elevation = startElevation + ((endElevation - startElevation) * fraction)
        } else {
            elevation = start.elevationMeters ?? end.elevationMeters
        }
        let timestamp: Date?
        if let startTime = start.timestamp, let endTime = end.timestamp {
            timestamp = startTime.addingTimeInterval(endTime.timeIntervalSince(startTime) * fraction)
        } else {
            timestamp = start.timestamp ?? end.timestamp
        }
        return GPXRoutePoint(
            index: start.index,
            latitude: start.latitude + ((end.latitude - start.latitude) * fraction),
            longitude: start.longitude + ((end.longitude - start.longitude) * fraction),
            elevationMeters: elevation,
            timestamp: timestamp
        )
    }
}

private final class GPXRouteXMLDelegate: NSObject, XMLParserDelegate {
    struct ParsedPoint {
        let latitude: Double
        let longitude: Double
        var elevationMeters: Double?
        var timestamp: Date?
    }

    private(set) var routeName: String?
    private(set) var points: [ParsedPoint] = []
    private var activePoint: ParsedPoint?
    private var activeField = ""
    private var fieldText = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes: [String: String] = [:]
    ) {
        let element = elementName.lowercased()
        if ["trkpt", "rtept", "wpt"].contains(element) {
            guard let latitude = Double(attributes["lat"] ?? ""),
                  let longitude = Double(attributes["lon"] ?? ""),
                  (-90...90).contains(latitude),
                  (-180...180).contains(longitude) else {
                activePoint = nil
                return
            }
            activePoint = ParsedPoint(latitude: latitude, longitude: longitude)
        } else if element == "name", activePoint == nil {
            activeField = "name"
            fieldText = ""
        } else if element == "ele", activePoint != nil {
            activeField = "elevation"
            fieldText = ""
        } else if element == "time", activePoint != nil {
            activeField = "time"
            fieldText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !activeField.isEmpty else { return }
        fieldText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let element = elementName.lowercased()
        let value = fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element {
        case "name" where activeField == "name":
            if !value.isEmpty { routeName = value }
            activeField = ""
        case "ele" where activeField == "elevation":
            activePoint?.elevationMeters = Double(value)
            activeField = ""
        case "time" where activeField == "time":
            activePoint?.timestamp = Self.parseTimestamp(value)
            activeField = ""
        case "trkpt", "rtept", "wpt":
            if let activePoint { points.append(activePoint) }
            activePoint = nil
            activeField = ""
        default:
            break
        }
        fieldText = ""
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}
