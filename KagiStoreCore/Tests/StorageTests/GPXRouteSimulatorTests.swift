// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest

final class GPXRouteSimulatorTests: XCTestCase {
    func testParsesGpxAndInterpolatesRouteByDistance() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="KagiStore">
          <trk><name>Sample Route</name><trkseg>
            <trkpt lat="0" lon="0"><ele>10</ele><time>2026-12-07T10:00:00Z</time></trkpt>
            <trkpt lat="0" lon="1"><ele>30</ele><time>2026-12-07T10:00:20Z</time></trkpt>
          </trkseg></trk>
        </gpx>
        """
        let route = try GPXRouteSimulator.parse(Data(gpx.utf8))
        let halfway = try XCTUnwrap(GPXRouteSimulator.location(in: route, progress: 0.5))

        XCTAssertEqual(route.name, "Sample Route")
        XCTAssertEqual(route.points.count, 2)
        XCTAssertGreaterThan(route.distanceMeters, 100_000)
        XCTAssertEqual(halfway.latitude, 0, accuracy: 0.0001)
        XCTAssertEqual(halfway.longitude, 0.5, accuracy: 0.0001)
        XCTAssertEqual(halfway.elevationMeters ?? 0, 20, accuracy: 0.001)
        XCTAssertEqual(halfway.timestamp?.timeIntervalSince1970 ?? 0, 1_796_637_610, accuracy: 1)
    }

    func testRejectsInvalidOrTooShortRoutes() throws {
        let invalid = Data("<gpx><trkpt lat=\"91\" lon=\"0\"/></gpx>".utf8)
        XCTAssertThrowsError(try GPXRouteSimulator.parse(invalid))

        let onePoint = Data("<gpx><trkpt lat=\"0\" lon=\"0\"/></gpx>".utf8)
        XCTAssertThrowsError(try GPXRouteSimulator.parse(onePoint))
    }
}
