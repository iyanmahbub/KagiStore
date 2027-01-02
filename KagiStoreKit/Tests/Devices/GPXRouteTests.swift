//
//  GPXRouteTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Route-file parsing for the location simulator. The topic list is
/// the behavior checklist from the M7 route checks (route-file
/// import); the expectations are KagiStore's own GPX semantics —
/// track points and waypoints both count, times become offsets when
/// every point carries one, and playback clamps at the ends.
final class GPXRouteTests: XCTestCase {
    private func parse(_ xml: String, defaultName: String = "Route") throws -> GPXRoute {
        try GPXRoute.parse(Data(xml.utf8), defaultName: defaultName)
    }

    func testTrackTimesBecomeOffsets() throws {
        let route = try parse(
            """
            <?xml version="1.0"?>
            <gpx version="1.1"><name>Morning</name><trk><trkseg>
              <trkpt lat="48.85" lon="2.35"><time>2026-11-01T10:00:00Z</time></trkpt>
              <trkpt lat="48.86" lon="2.36"><time>2026-11-01T10:00:30.5Z</time></trkpt>
            </trkseg></trk></gpx>
            """)
        XCTAssertEqual(route.name, "Morning")
        XCTAssertEqual(route.coordinateCount, 2)
        XCTAssertEqual(route.points[0].latitude, 48.85, accuracy: 0.0001)
        XCTAssertEqual(route.points[0].offset, 0)
        XCTAssertEqual(
            route.points[1].offset, 30.5, accuracy: 0.001,
            "fractional seconds parse and become offsets from the start")
        XCTAssertEqual(route.duration, 30.5, accuracy: 0.001)
    }

    // Keep these focused cases alphabetically ahead of the other route
    // tests: the CI crash was reported while parsing three untimed
    // waypoints, and isolating input size/newline placement distinguishes
    // parser input from suite teardown failures.
    func testAWaypointWithoutTimeOnePoint() throws {
        let route = try parse(#"<gpx version="1.1"><wpt lat="1.5" lon="2.5"/></gpx>"#)
        XCTAssertEqual(route.points.map(\.offset), [0])
    }

    func testBWaypointsWithoutTimesTwoPoints() throws {
        let route = try parse(#"<gpx version="1.1"><wpt lat="1.5" lon="2.5"/><wpt lat="3.5" lon="4.5"/></gpx>"#)
        XCTAssertEqual(route.points.map(\.offset), [0, 1])
    }

    func testCThreeWaypointsWithoutTimesSingleLine() throws {
        let route = try parse(#"<gpx version="1.1"><wpt lat="1.5" lon="2.5"/><wpt lat="3.5" lon="4.5"/><wpt lat="5.5" lon="6.5"/></gpx>"#)
        XCTAssertEqual(route.coordinateCount, 3)
        XCTAssertEqual(route.points.map(\.offset), [0, 1, 2])
        if route.points.count > 2 {
            XCTAssertEqual(route.points[2].latitude, 5.5, accuracy: 0.0001)
        }
    }

    func testDThreeWaypointsWithoutTimesWithLineBreak() throws {
        let route = try parse(
            """
            <gpx version="1.1"><wpt lat="1.5" lon="2.5"/><wpt lat="3.5" lon="4.5"/>
            <wpt lat="5.5" lon="6.5"/></gpx>
            """)
        XCTAssertEqual(route.coordinateCount, 3)
        XCTAssertEqual(route.points.map(\.offset), [0, 1, 2])
        if route.points.count > 2 {
            XCTAssertEqual(route.points[2].latitude, 5.5, accuracy: 0.0001)
        }
    }

    func testMixedTimesFallBackToEvenSpacing() throws {
        // One point without a time disqualifies the whole file from
        // time-based offsets — playback must not jump.
        let route = try parse(
            """
            <gpx version="1.1"><trk><trkseg>
              <trkpt lat="1" lon="1"><time>2026-11-01T10:00:00Z</time></trkpt>
              <trkpt lat="2" lon="2"/>
            </trkseg></trk></gpx>
            """)
        XCTAssertEqual(route.points.map(\.offset), [0, 1])
    }

    func testTrackPointsAndWaypointsBothCount() throws {
        let route = try parse(
            """
            <gpx version="1.1">
              <wpt lat="1" lon="1"/>
              <trk><trkseg><trkpt lat="2" lon="2"/></trkseg></trk>
            </gpx>
            """)
        XCTAssertEqual(
            route.coordinateCount, 2,
            "document order: the waypoint and the track point both load")
    }

    func testNameFallsBackToTheDefault() throws {
        let unnamed = try parse(#"<gpx version="1.1"><wpt lat="1" lon="1"/></gpx>"#)
        XCTAssertEqual(unnamed.name, "Route")
        let named = try parse(
            #"<gpx version="1.1"><name>Commute</name><wpt lat="1" lon="1"/></gpx>"#,
            defaultName: "ignored")
        XCTAssertEqual(named.name, "Commute")
    }

    func testMissingPointsThrows() {
        XCTAssertThrowsError(try parse(#"<gpx version="1.1"></gpx>"#)) { error in
            guard case StoreError.decodingFailed = error else {
                return XCTFail("expected decodingFailed, got \(error)")
            }
        }
    }

    func testNonXMLThrows() {
        XCTAssertThrowsError(try parse("definitely not xml")) { error in
            guard case StoreError.decodingFailed = error else {
                return XCTFail("expected decodingFailed, got \(error)")
            }
        }
    }

    func testRejectsNonGPXRoot() {
        XCTAssertThrowsError(try parse(#"<routes><wpt lat="1" lon="2"/></routes>"#))
    }

    func testRejectsOutOfRangeOrNonFiniteCoordinates() {
        XCTAssertThrowsError(try parse(#"<gpx><wpt lat="91" lon="2"/></gpx>"#))
        XCTAssertThrowsError(try parse(#"<gpx><wpt lat="1" lon="181"/></gpx>"#))
        XCTAssertThrowsError(try parse(#"<gpx><wpt lat="NaN" lon="2"/></gpx>"#))
    }

    func testRejectsNonMonotonicTimestamps() {
        XCTAssertThrowsError(
            try parse(
                """
                <gpx><trk><trkseg>
                  <trkpt lat="1" lon="1"><time>2026-11-01T10:00:10Z</time></trkpt>
                  <trkpt lat="2" lon="2"><time>2026-11-01T10:00:00Z</time></trkpt>
                </trkseg></trk></gpx>
                """))
    }

    func testRejectsOversizedRouteDocument() {
        let oversized = Data(repeating: 32, count: GPXRoute.maximumInputBytes + 1)
        XCTAssertThrowsError(try GPXRoute.parse(oversized))
    }

    func testPointAtClampsToTheRouteEnds() throws {
        let route = try parse(
            """
            <gpx version="1.1"><trk><trkseg>
              <trkpt lat="1" lon="1"><time>2026-11-01T10:00:00Z</time></trkpt>
              <trkpt lat="2" lon="2"><time>2026-11-01T10:00:10Z</time></trkpt>
            </trkseg></trk></gpx>
            """)
        XCTAssertEqual(
            route.point(at: -5)?.latitude, 1,
            "before the start holds the first point")
        XCTAssertEqual(
            route.point(at: 4)?.latitude ?? 0, 1.4,
            accuracy: 0.0001,
            "mid-route interpolates between the bracketing points")
        XCTAssertEqual(
            route.point(at: 999)?.latitude, 2,
            "past the end holds the last point")
    }

    func testDefaultNameComesFromTheFileURL() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("evening-ride.gpx")
        try Data(#"<gpx version="1.1"><wpt lat="1" lon="1"/></gpx>"#.utf8)
            .write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let route = try GPXRoute.parse(contentsOf: url)
        XCTAssertEqual(
            route.name, "evening-ride",
            "a file without <name> keeps its file name")
    }
}
