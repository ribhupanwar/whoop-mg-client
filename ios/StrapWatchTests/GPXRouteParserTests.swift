import XCTest
@testable import StrapWatchExtension
import CoreLocation

final class GPXRouteParserTests: XCTestCase {
    
    func testParseSimpleGPX() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Test">
            <trk>
                <name>Test Route</name>
                <trkseg>
                    <trkpt lat="37.7749" lon="-122.4194"><ele>10</ele><time>2024-01-01T10:00:00Z</time></trkpt>
                    <trkpt lat="37.7750" lon="-122.4195"><ele>12</ele><time>2024-01-01T10:00:10Z</time></trkpt>
                    <trkpt lat="37.7751" lon="-122.4196"><ele>15</ele><time>2024-01-01T10:00:20Z</time></trkpt>
                </trkseg>
            </trk>
        </gpx>
        """
        
        let data = gpx.data(using: .utf8)!
        let result = try GPXRouteParser.parse(data)
        
        XCTAssertEqual(result.route.count, 3)
        XCTAssertEqual(result.name, "Test Route")
        XCTAssertEqual(result.route[0].coordinate.latitude, 37.7749, accuracy: 0.0001)
        XCTAssertEqual(result.route[0].coordinate.longitude, -122.4194, accuracy: 0.0001)
        XCTAssertEqual(result.route[0].altitude, 10, accuracy: 0.1)
    }
    
    func testParseGPXWithoutElevation() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
            <trk>
                <trkseg>
                    <trkpt lat="37.7749" lon="-122.4194"/>
                    <trkpt lat="37.7750" lon="-122.4195"/>
                </trkseg>
            </trk>
        </gpx>
        """
        
        let data = gpx.data(using: .utf8)!
        let result = try GPXRouteParser.parse(data)
        
        XCTAssertEqual(result.route.count, 2)
        XCTAssertEqual(result.route[0].altitude, 0, accuracy: 0.1)
    }
    
    func testParseInvalidGPX() throws {
        let gpx = "not valid xml"
        let data = gpx.data(using: .utf8)!
        
        XCTAssertThrowsError(try GPXRouteParser.parse(data)) { error in
            XCTAssertTrue(error is GPXRouteParser.ParseError)
        }
    }
    
    func testParseEmptyGPX() throws {
        let gpx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
            <trk>
                <trkseg>
                </trkseg>
            </trk>
        </gpx>
        """
        
        let data = gpx.data(using: .utf8)!
        
        XCTAssertThrowsError(try GPXRouteParser.parse(data)) { error in
            XCTAssertTrue(error is GPXRouteParser.ParseError)
            if case GPXRouteParser.ParseError.noTrackPoints = error {
                // Expected
            } else {
                XCTFail("Expected noTrackPoints error")
            }
        }
    }
    
    func testSimplifyRoute() throws {
        // Create a route with redundant points on a straight line
        var route: [CLLocation] = []
        let start = Date()
        
        for i in 0..<100 {
            let lat = 37.7749 + Double(i) * 0.00001
            let lon = -122.4194 + Double(i) * 0.00001
            let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(Double(i)))
            route.append(loc)
        }
        
        let simplified = GPXRouteParser.simplify(route, tolerance: 1.0)
        
        // Should keep start, end, and maybe a few intermediate points
        XCTAssertLessThan(simplified.count, route.count)
        XCTAssertEqual(try XCTUnwrap(simplified.first?.coordinate.latitude), try XCTUnwrap(route.first?.coordinate.latitude), accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(simplified.last?.coordinate.latitude), try XCTUnwrap(route.last?.coordinate.latitude), accuracy: 0.0001)
    }
    
    func testRouteDistance() throws {
        var route: [CLLocation] = []
        
        // ~100m segments
        route.append(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        route.append(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7758, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date())) // ~100m north
        
        let distance = GPXRouteParser.routeDistance(route)
        
        XCTAssertGreaterThan(distance, 90)
        XCTAssertLessThan(distance, 110)
    }
    
    func testRouteBounds() throws {
        var route: [CLLocation] = []
        
        route.append(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        route.append(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7759, longitude: -122.4184), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        route.append(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 37.7739, longitude: -122.4204), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date()))
        
        let bounds = GPXRouteParser.routeBounds(route)
        
        XCTAssertNotNil(bounds)
        XCTAssertEqual(try XCTUnwrap(bounds?.minLat), 37.7739, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(bounds?.maxLat), 37.7759, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(bounds?.minLon), -122.4204, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(bounds?.maxLon), -122.4184, accuracy: 0.0001)
    }
}