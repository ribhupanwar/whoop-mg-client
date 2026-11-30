import Foundation
import CoreLocation

/// GPX route parser for importing planned routes.
/// Supports standard GPX 1.1 with <trk><trkseg><trkpt> structure.
enum GPXRouteParser {
    struct ParseResult {
        let route: [CLLocation]
        let name: String?
        let metadata: [String: String]
    }
    
    enum ParseError: Error, LocalizedError {
        case invalidXML
        case noTrackPoints
        case coordinateParsingFailed
        
        var errorDescription: String? {
            switch self {
            case .invalidXML: return "Invalid GPX file format"
            case .noTrackPoints: return "No track points found in GPX"
            case .coordinateParsingFailed: return "Failed to parse coordinates"
            }
        }
    }
    
    /// Parse GPX data and return route as CLLocation array.
    /// - Parameter data: GPX file data
    /// - Returns: Parsed route with metadata
    static func parse(_ data: Data) throws -> ParseResult {
        let parser = XMLParser(data: data)
        let delegate = GPXParserDelegate()
        parser.delegate = delegate
        
        guard parser.parse() else {
            throw ParseError.invalidXML
        }
        
        guard !delegate.route.isEmpty else {
            throw ParseError.noTrackPoints
        }
        
        return ParseResult(
            route: delegate.route,
            name: delegate.trackName,
            metadata: delegate.metadata
        )
    }
    
    /// Parse GPX from file URL.
    static func parse(url: URL) throws -> ParseResult {
        let data = try Data(contentsOf: url)
        return try parse(data)
    }
    
    /// Simplify route using Douglas-Peucker algorithm for watch display.
    /// - Parameters:
    ///   - route: Original route points
    ///   - tolerance: Simplification tolerance in meters
    /// - Returns: Simplified route
    static func simplify(_ route: [CLLocation], tolerance: Double = 5.0) -> [CLLocation] {
        guard route.count > 2 else { return route }
        
        func perpendicularDistance(_ point: CLLocation, _ lineStart: CLLocation, _ lineEnd: CLLocation) -> Double {
            // Calculate perpendicular distance from point to line segment
            let x0 = point.coordinate.longitude
            let y0 = point.coordinate.latitude
            let x1 = lineStart.coordinate.longitude
            let y1 = lineStart.coordinate.latitude
            let x2 = lineEnd.coordinate.longitude
            let y2 = lineEnd.coordinate.latitude
            
            let numerator = abs((x2 - x1) * (y1 - y0) - (x1 - x0) * (y2 - y1))
            let denominator = sqrt(pow(x2 - x1, 2) + pow(y2 - y1, 2))
            
            // Convert to meters (approximate at equator)
            return (denominator > 0 ? numerator / denominator : 0) * 111320
        }
        
        func simplifyRecursive(_ points: [CLLocation], _ start: Int, _ end: Int, _ tolerance: Double, _ results: inout [CLLocation]) {
            var maxDistance = 0.0
            var index = 0
            
            for i in (start + 1)..<end {
                let distance = perpendicularDistance(points[i], points[start], points[end])
                if distance > maxDistance {
                    maxDistance = distance
                    index = i
                }
            }
            
            if maxDistance > tolerance {
                simplifyRecursive(points, start, index, tolerance, &results)
                results.append(points[index])
                simplifyRecursive(points, index, end, tolerance, &results)
            }
        }
        
        var simplified: [CLLocation] = [route.first!]
        simplifyRecursive(route, 0, route.count - 1, tolerance, &simplified)
        simplified.append(route.last!)
        
        return simplified
    }
    
    /// Calculate total distance of route in meters.
    static func routeDistance(_ route: [CLLocation]) -> Double {
        guard route.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<route.count {
            total += route[i].distance(from: route[i-1])
        }
        return total
    }
    
    /// Calculate bounding box of route.
    static func routeBounds(_ route: [CLLocation]) -> (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)? {
        guard !route.isEmpty else { return nil }
        let lats = route.map { $0.coordinate.latitude }
        let lons = route.map { $0.coordinate.longitude }
        return (lats.min()!, lats.max()!, lons.min()!, lons.max()!)
    }
}

// MARK: - XML Parser Delegate

private class GPXParserDelegate: NSObject, XMLParserDelegate {
    var route: [CLLocation] = []
    var trackName: String?
    var metadata: [String: String] = [:]
    
    private var currentElement = ""
    private var currentTrackPoint: (lat: Double?, lon: Double?, ele: Double?, time: Date?)?
    private var inTrack = false
    private var inTrackSegment = false
    private var currentText = ""
    private let dateFormatter = ISO8601DateFormatter()
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentElement = elementName
        currentText = ""
        
        switch elementName {
        case "trk":
            inTrack = true
        case "trkseg":
            inTrackSegment = true
        case "trkpt":
            if inTrack && inTrackSegment,
               let latStr = attributeDict["lat"],
               let lonStr = attributeDict["lon"],
               let lat = Double(latStr),
               let lon = Double(lonStr) {
                currentTrackPoint = (lat, lon, nil, nil)
            }
        case "name":
            if inTrack && trackName == nil {
                // Track name
            }
        case "metadata":
            // Metadata section
            break
        default:
            break
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        
        switch elementName {
        case "trk":
            inTrack = false
        case "trkseg":
            inTrackSegment = false
        case "trkpt":
            if let point = currentTrackPoint,
               let lat = point.lat,
               let lon = point.lon {
                let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                var location: CLLocation
                if let ele = point.ele, let time = point.time {
                    location = CLLocation(coordinate: coordinate, altitude: ele, horizontalAccuracy: 0, verticalAccuracy: 0, timestamp: time)
                } else if let ele = point.ele {
                    location = CLLocation(coordinate: coordinate, altitude: ele, horizontalAccuracy: 0, verticalAccuracy: 0, timestamp: Date())
                } else {
                    location = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: 0, verticalAccuracy: 0, timestamp: Date())
                }
                route.append(location)
            }
            currentTrackPoint = nil
        case "name":
            if inTrack && trackName == nil && !text.isEmpty {
                trackName = text
            }
        case "ele":
            if var point = currentTrackPoint, let ele = Double(text) {
                point.ele = ele
                currentTrackPoint = point
            }
        case "time":
            if var point = currentTrackPoint, let time = dateFormatter.date(from: text) {
                point.time = time
                currentTrackPoint = point
            }
        case "author", "copyright", "link", "description", "keywords":
            if !text.isEmpty {
                metadata[elementName] = text
            }
        default:
            break
        }
        
        currentText = ""
    }
    
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        // Error will be caught by parser.parse() return value
    }
}