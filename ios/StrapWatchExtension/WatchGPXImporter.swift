import Foundation
import CoreLocation

/// GPX route importer for watchOS
struct WatchGPXImporter {
    struct ImportResult {
        let route: [WatchRoutePoint]
        let name: String?
        let distanceMeters: Double
        let elevationGain: Double
        let boundingBox: (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)?
    }
    
    enum ImportError: Error, LocalizedError {
        case invalidXML
        case noTrackPoints
        case parseError(String)
        
        var errorDescription: String? {
            switch self {
            case .invalidXML: return "Invalid GPX file format"
            case .noTrackPoints: return "No track points found in GPX"
            case .parseError(let msg): return "Parse error: \(msg)"
            }
        }
    }
    
    static func importGPX(from data: Data) throws -> ImportResult {
        let parser = XMLParser(data: data)
        let delegate = GPXParserDelegate()
        parser.delegate = delegate
        
        guard parser.parse() else {
            throw ImportError.parseError(parser.parserError?.localizedDescription ?? "Unknown error")
        }
        
        guard !delegate.trackPoints.isEmpty else {
            throw ImportError.noTrackPoints
        }
        
        // Convert to WatchRoutePoint
        let route = delegate.trackPoints.enumerated().map { index, point in
            WatchRoutePoint(
                latitude: point.latitude,
                longitude: point.longitude,
                unix: point.time?.timeIntervalSince1970 ?? Date().timeIntervalSince1970 + Double(index),
                accuracyMeters: 0,
                heartRate: point.heartRate,
                pace: nil,
                elevation: point.elevation
            )
        }
        
        // Calculate distance
        var totalDistance = 0.0
        var elevationGain = 0.0
        var prevElevation: Double?
        var minLat = Double.greatestFiniteMagnitude
        var maxLat = -Double.greatestFiniteMagnitude
        var minLon = Double.greatestFiniteMagnitude
        var maxLon = -Double.greatestFiniteMagnitude
        
        for (index, point) in delegate.trackPoints.enumerated() {
            minLat = min(minLat, point.latitude)
            maxLat = max(maxLat, point.latitude)
            minLon = min(minLon, point.longitude)
            maxLon = max(maxLon, point.longitude)
            
            if index > 0 {
                let prev = delegate.trackPoints[index - 1]
                let loc1 = CLLocation(latitude: prev.latitude, longitude: prev.longitude)
                let loc2 = CLLocation(latitude: point.latitude, longitude: point.longitude)
                totalDistance += loc1.distance(from: loc2)
            }
            
            if let elev = point.elevation {
                if let prev = prevElevation, elev > prev {
                    elevationGain += elev - prev
                }
                prevElevation = elev
            }
        }
        
        return ImportResult(
            route: route,
            name: delegate.trackName,
            distanceMeters: totalDistance,
            elevationGain: elevationGain,
            boundingBox: (minLat, maxLat, minLon, maxLon)
        )
    }
    
    static func importGPX(from url: URL) throws -> ImportResult {
        let data = try Data(contentsOf: url)
        return try importGPX(from: data)
    }
}

private class GPXParserDelegate: NSObject, XMLParserDelegate {
    var trackPoints: [GPXTrackPoint] = []
    var trackName: String?
    
    private var currentElement = ""
    private var currentTrackPoint: GPXTrackPoint?
    private var currentText = ""
    private var inTrack = false
    private var inTrackSegment = false
    
    struct GPXTrackPoint {
        let latitude: Double
        let longitude: Double
        let elevation: Double?
        let time: Date?
        let heartRate: Int?
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentElement = elementName
        currentText = ""
        
        if elementName == "trk" { inTrack = true }
        if elementName == "trkseg" { inTrackSegment = true }

        if elementName == "trkpt" || elementName == "rtept" || elementName == "wpt" {
            if let latStr = attributeDict["lat"], let lonStr = attributeDict["lon"],
               let lat = Double(latStr), let lon = Double(lonStr) {
                currentTrackPoint = GPXTrackPoint(
                    latitude: lat,
                    longitude: lon,
                    elevation: nil,
                    time: nil,
                    heartRate: nil
                )
            }
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "name":
            if inTrack && trackName == nil {
                trackName = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case "ele":
            if var point = currentTrackPoint,
               let elev = Double(currentText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                currentTrackPoint = GPXTrackPoint(
                    latitude: point.latitude,
                    longitude: point.longitude,
                    elevation: elev,
                    time: point.time,
                    heartRate: point.heartRate
                )
            }
        case "time":
            if var point = currentTrackPoint {
                let formatter = ISO8601DateFormatter()
                let rawTime = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let parsedTime = formatter.date(from: rawTime)
                formatter.formatOptions = [.withInternetDateTime]
                if let time = parsedTime ?? formatter.date(from: rawTime) {
                    currentTrackPoint = GPXTrackPoint(
                        latitude: point.latitude,
                        longitude: point.longitude,
                        elevation: point.elevation,
                        time: time,
                        heartRate: point.heartRate
                    )
                }
            }
        case "hr":
            // Garmin heart rate extension (both plain <hr> and <gpxtpx:hr>)
            if var point = currentTrackPoint,
               let hr = Int(currentText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                currentTrackPoint = GPXTrackPoint(
                    latitude: point.latitude,
                    longitude: point.longitude,
                    elevation: point.elevation,
                    time: point.time,
                    heartRate: hr
                )
            }
        case "gpxtpx:hr":
            // Garmin TrackPointExtension heart rate (namespace-prefixed)
            if var point = currentTrackPoint,
               let hr = Int(currentText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                currentTrackPoint = GPXTrackPoint(
                    latitude: point.latitude,
                    longitude: point.longitude,
                    elevation: point.elevation,
                    time: point.time,
                    heartRate: hr
                )
            }
        case "trkpt", "rtept", "wpt":
            if let point = currentTrackPoint {
                trackPoints.append(point)
                currentTrackPoint = nil
            }
        case "trk":
            inTrack = false
        case "trkseg":
            inTrackSegment = false
        default:
            break
        }
    }
}