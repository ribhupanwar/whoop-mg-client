import Foundation
import CoreLocation

/// Offline route geometry storage and breadcrumb navigation for watchOS
final class WatchRouteStore {
    static let shared = WatchRouteStore()
    
    private let routesDirectory: URL
    private let indexFile: URL
    private let fileManager = FileManager.default
    
    private init() {
        let supportDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        routesDirectory = supportDir.appendingPathComponent("StrapWatch/Routes", isDirectory: true)
        indexFile = routesDirectory.appendingPathComponent("index.json")
        try? fileManager.createDirectory(at: routesDirectory, withIntermediateDirectories: true)
    }
    
    struct RouteRecord: Codable, Identifiable, Equatable {
        let id: UUID
        let name: String
        let source: RouteSource
        let createdAt: Date
        let distanceMeters: Double
        let elevationGain: Double
        let boundingBox: BoundingBox?
        let pointCount: Int
        let fileName: String // Geometry file name
        var lastUsed: Date?
        var useCount: Int = 0
    }
    
    enum RouteSource: String, Codable, Equatable {
        case gpxImport
        case recordedWorkout
        case manualCreation
        case shared
    }
    
    struct BoundingBox: Codable, Equatable {
        let minLat: Double
        let maxLat: Double
        let minLon: Double
        let maxLon: Double
    }
    
    struct RouteGeometry: Codable, Equatable {
        let points: [WatchRoutePoint]
        let simplifiedPoints: [WatchRoutePoint]? // For low-zoom display
        let turnGuidance: [WatchTurnGuidance]?
        let segments: [RouteSegment]?
    }
    
    struct RouteSegment: Codable, Equatable {
        let startIndex: Int
        let endIndex: Int
        let distanceMeters: Double
        let elevationGain: Double
        let grade: Double // Average grade percentage
        let terrainType: TerrainType
    }
    
    enum TerrainType: String, Codable, Equatable {
        case road
        case trail
        case track
        case mixed
        case unknown
    }
    
    // MARK: - Index Management
    
    func allRoutes() -> [RouteRecord] {
        guard let data = try? Data(contentsOf: indexFile),
              let routes = try? JSONDecoder().decode([RouteRecord].self, from: data) else {
            return []
        }
        return routes.sorted { $0.createdAt > $1.createdAt }
    }
    
    func saveRoute(_ record: RouteRecord, geometry: RouteGeometry) throws {
        var routes = allRoutes()
        
        // Update or add
        if let index = routes.firstIndex(where: { $0.id == record.id }) {
            routes[index] = record
        } else {
            routes.append(record)
        }
        
        // Save index
        let indexData = try JSONEncoder().encode(routes)
        try indexData.write(to: indexFile, options: [.atomic])
        
        // Save geometry
        let geometryFile = routesDirectory.appendingPathComponent(record.fileName)
        let geometryData = try JSONEncoder().encode(geometry)
        try geometryData.write(to: geometryFile, options: [.atomic])
    }
    
    func deleteRoute(id: UUID) throws {
        var routes = allRoutes()
        guard let record = routes.first(where: { $0.id == id }) else { return }
        
        // Delete geometry file
        let geometryFile = routesDirectory.appendingPathComponent(record.fileName)
        try? fileManager.removeItem(at: geometryFile)
        
        // Update index
        routes.removeAll { $0.id == id }
        let indexData = try JSONEncoder().encode(routes)
        try indexData.write(to: indexFile, options: [.atomic])
    }
    
    func loadGeometry(for record: RouteRecord) -> RouteGeometry? {
        let geometryFile = routesDirectory.appendingPathComponent(record.fileName)
        guard let data = try? Data(contentsOf: geometryFile),
              let geometry = try? JSONDecoder().decode(RouteGeometry.self, from: data) else {
            return nil
        }
        return geometry
    }
    
    func markRouteUsed(id: UUID) {
        var routes = allRoutes()
        if let index = routes.firstIndex(where: { $0.id == id }) {
            routes[index].lastUsed = Date()
            routes[index].useCount += 1
            try? saveIndex(routes)
        }
    }
    
    private func saveIndex(_ routes: [RouteRecord]) throws {
        let indexData = try JSONEncoder().encode(routes)
        try indexData.write(to: indexFile, options: [.atomic])
    }
    
    // MARK: - GPX Import
    
    func importGPX(from data: Data, name: String? = nil) throws -> RouteRecord {
        let result = try WatchGPXImporter.importGPX(from: data)
        
        let id = UUID()
        let fileName = "\(id.uuidString).geometry.json"
        
        // Simplify route for low-zoom display (Douglas-Peucker)
        let simplified = simplifyRoute(result.route, tolerance: 10.0) // 10m tolerance
        
        // Compute turn guidance
        let turns = computeTurnGuidance(from: result.route)
        
        // Compute segments with terrain classification
        let segments = computeSegments(from: result.route)
        
        let geometry = RouteGeometry(
            points: result.route,
            simplifiedPoints: simplified,
            turnGuidance: turns,
            segments: segments
        )
        
        let record = RouteRecord(
            id: id,
            name: name ?? result.name ?? "Imported Route",
            source: .gpxImport,
            createdAt: Date(),
            distanceMeters: result.distanceMeters,
            elevationGain: result.elevationGain,
            boundingBox: result.boundingBox.map { BoundingBox(minLat: $0.0, maxLat: $0.1, minLon: $0.2, maxLon: $0.3) },
            pointCount: result.route.count,
            fileName: fileName
        )
        
        try saveRoute(record, geometry: geometry)
        return record
    }
    
    func importGPX(from url: URL) throws -> RouteRecord {
        let data = try Data(contentsOf: url)
        let name = url.deletingPathExtension().lastPathComponent
        return try importGPX(from: data, name: name)
    }
    
    // MARK: - Route Simplification (Douglas-Peucker)
    
    private func simplifyRoute(_ points: [WatchRoutePoint], tolerance: Double) -> [WatchRoutePoint] {
        guard points.count > 2 else { return points }
        
        // Convert to CLLocation for distance calculations
        let locations = points.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        
        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        
        simplifyRecursive(locations, start: 0, end: points.count - 1, tolerance: tolerance, keep: &keep)
        
        return points.enumerated().compactMap { index, point in
            keep[index] ? point : nil
        }
    }
    
    private func simplifyRecursive(_ locations: [CLLocation], start: Int, end: Int, tolerance: Double, keep: inout [Bool]) {
        guard end > start + 1 else { return }
        
        var maxDistance = 0.0
        var maxIndex = start
        
        let startLoc = locations[start]
        let endLoc = locations[end]
        
        for i in (start + 1)..<end {
            let distance = perpendicularDistance(locations[i], toLine: (startLoc, endLoc))
            if distance > maxDistance {
                maxDistance = distance
                maxIndex = i
            }
        }
        
        if maxDistance > tolerance {
            keep[maxIndex] = true
            simplifyRecursive(locations, start: start, end: maxIndex, tolerance: tolerance, keep: &keep)
            simplifyRecursive(locations, start: maxIndex, end: end, tolerance: tolerance, keep: &keep)
        }
    }
    
    private func perpendicularDistance(_ point: CLLocation, toLine line: (CLLocation, CLLocation)) -> Double {
        // Simplified: use cross-track distance
        let start = line.0
        let end = line.1
        
        // Convert to radians
        let lat1 = start.coordinate.latitude * .pi / 180
        let lon1 = start.coordinate.longitude * .pi / 180
        let lat2 = end.coordinate.latitude * .pi / 180
        let lon2 = end.coordinate.longitude * .pi / 180
        let lat3 = point.coordinate.latitude * .pi / 180
        let lon3 = point.coordinate.longitude * .pi / 180
        
        // Cross-track distance formula
        let d13 = start.distance(from: point) / 6371000 // Earth radius in meters
        let theta13 = atan2(sin(lon3 - lon1) * cos(lat3), cos(lat1) * sin(lat3) - sin(lat1) * cos(lat3) * cos(lon3 - lon1))
        let theta12 = atan2(sin(lon2 - lon1) * cos(lat2), cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(lon2 - lon1))
        
        let dxt = asin(sin(d13) * sin(theta13 - theta12)) * 6371000
        return abs(dxt)
    }
    
    // MARK: - Turn Guidance Computation
    
    private func computeTurnGuidance(from points: [WatchRoutePoint]) -> [WatchTurnGuidance] {
        guard points.count >= 3 else { return [] }
        
        var turns: [WatchTurnGuidance] = []
        var distanceFromStart = 0.0
        
        for i in 1..<points.count-1 {
            let prev = CLLocation(latitude: points[i-1].latitude, longitude: points[i-1].longitude)
            let curr = CLLocation(latitude: points[i].latitude, longitude: points[i].longitude)
            let next = CLLocation(latitude: points[i+1].latitude, longitude: points[i+1].longitude)
            
            distanceFromStart += prev.distance(from: curr)
            
            let bearing1 = bearing(from: prev, to: curr)
            let bearing2 = bearing(from: curr, to: next)
            let angleDiff = abs(bearing2 - bearing1).truncatingRemainder(dividingBy: 360)
            let turnAngle = min(angleDiff, 360 - angleDiff)
            
            if turnAngle > 25 { // Significant turn threshold
                let direction: TurnDirection
                let diff = (bearing2 - bearing1).truncatingRemainder(dividingBy: 360)
                if diff > 180 {
                    direction = .left
                } else if diff < -180 {
                    direction = .right
                } else if diff > 0 {
                    direction = .right
                } else {
                    direction = .left
                }
                
                turns.append(WatchTurnGuidance(
                    location: points[i],
                    direction: direction,
                    angle: turnAngle,
                    distanceFromStart: distanceFromStart
                ))
            }
        }
        
        return turns
    }
    
    private func bearing(from: CLLocation, to: CLLocation) -> Double {
        let lat1 = from.coordinate.latitude * .pi / 180
        let lon1 = from.coordinate.longitude * .pi / 180
        let lat2 = to.coordinate.latitude * .pi / 180
        let lon2 = to.coordinate.longitude * .pi / 180
        
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let bearing = atan2(y, x) * 180 / .pi
        return (bearing + 360).truncatingRemainder(dividingBy: 360)
    }
    
    // MARK: - Segment Computation with Terrain Classification
    
    private func computeSegments(from points: [WatchRoutePoint]) -> [RouteSegment] {
        guard points.count >= 2 else { return [] }
        
        var segments: [RouteSegment] = []
        var segmentStart = 0
        var segmentDistance = 0.0
        var segmentElevationGain = 0.0
        var prevElevation: Double?
        
        for i in 1..<points.count {
            let prev = CLLocation(latitude: points[i-1].latitude, longitude: points[i-1].longitude)
            let curr = CLLocation(latitude: points[i].latitude, longitude: points[i].longitude)
            let delta = prev.distance(from: curr)
            
            segmentDistance += delta
            
            if let prevElev = points[i-1].elevation,
               let currElev = points[i].elevation,
               currElev > prevElev {
                segmentElevationGain += currElev - prevElev
            }
            
            // Create segment every ~1km or at significant terrain changes
            if segmentDistance >= 1000 || i == points.count - 1 {
                let grade = segmentDistance > 0 ? (segmentElevationGain / segmentDistance) * 100 : 0
                let terrain = classifyTerrain(grade: grade, points: Array(points[segmentStart...i]))
                
                segments.append(RouteSegment(
                    startIndex: segmentStart,
                    endIndex: i,
                    distanceMeters: segmentDistance,
                    elevationGain: segmentElevationGain,
                    grade: grade,
                    terrainType: terrain
                ))
                
                segmentStart = i
                segmentDistance = 0
                segmentElevationGain = 0
            }
        }
        
        return segments
    }
    
    private func classifyTerrain(grade: Double, points: [WatchRoutePoint]) -> TerrainType {
        // Simple classification based on grade variability
        let elevations = points.compactMap { $0.elevation }
        guard elevations.count > 2 else { return .unknown }
        
        let elevationChanges = zip(elevations, elevations.dropFirst()).map { abs($1 - $0) }
        let avgChange = elevationChanges.reduce(0, +) / Double(elevationChanges.count)
        let maxChange = elevationChanges.max() ?? 0
        
        if maxChange > 50 || avgChange > 10 {
            return .trail
        } else if abs(grade) < 2 && maxChange < 10 {
            return .road
        } else {
            return .mixed
        }
    }
    
    #if DEBUG
    func testSimplifyRoute(_ points: [WatchRoutePoint], tolerance: Double) -> [WatchRoutePoint] {
        simplifyRoute(points, tolerance: tolerance)
    }

    func testComputeTurnGuidance(from points: [WatchRoutePoint]) -> [WatchTurnGuidance] {
        computeTurnGuidance(from: points)
    }

    func testClassifyTerrain(grade: Double, points: [WatchRoutePoint]) -> TerrainType {
        classifyTerrain(grade: grade, points: points)
    }
    #endif

    // MARK: - Breadcrumb Navigation
    
    /// Get the next breadcrumb (upcoming turn or waypoint) from current location
    func nextBreadcrumb(from currentLocation: CLLocation, along route: [WatchRoutePoint], turns: [WatchTurnGuidance]) -> (turn: WatchTurnGuidance?, distance: Double)? {
        // Find closest point on route
        var closestIndex = 0
        var minDistance = Double.greatestFiniteMagnitude
        
        for (index, point) in route.enumerated() {
            let routeLoc = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = currentLocation.distance(from: routeLoc)
            if distance < minDistance {
                minDistance = distance
                closestIndex = index
            }
        }
        
        // Find next turn after current position
        for turn in turns {
            // Find turn index in route
            if let turnIndex = route.firstIndex(where: { $0.latitude == turn.location.latitude && $0.longitude == turn.location.longitude }),
               turnIndex > closestIndex {
                // Calculate distance along route to turn
                var distanceToTurn = 0.0
                for i in closestIndex..<turnIndex {
                    let p1 = CLLocation(latitude: route[i].latitude, longitude: route[i].longitude)
                    let p2 = CLLocation(latitude: route[i+1].latitude, longitude: route[i+1].longitude)
                    distanceToTurn += p1.distance(from: p2)
                }
                return (turn, distanceToTurn)
            }
        }
        
        return nil
    }
    
    /// Check if off-route
    func isOffRoute(currentLocation: CLLocation, route: [WatchRoutePoint], threshold: Double = 25) -> (offRoute: Bool, distance: Double) {
        var minDistance = Double.greatestFiniteMagnitude
        
        for point in route {
            let routeLoc = CLLocation(latitude: point.latitude, longitude: point.longitude)
            let distance = currentLocation.distance(from: routeLoc)
            minDistance = min(minDistance, distance)
        }
        
        return (minDistance > threshold, minDistance)
    }
}