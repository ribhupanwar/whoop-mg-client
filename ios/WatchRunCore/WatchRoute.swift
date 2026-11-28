import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct WatchRoute: Codable {
    struct Turn: Codable {
        enum Direction: String, Codable { case left, right, straight }
        let point: WatchFix
        let direction: Direction
    }

    let segments: [[WatchFix]]
    var turns: [Turn]?
    var sentAt: Date?

    init(gpx data: Data) throws {
        guard data.count <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let reader = GPXReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.isGPX else { throw CocoaError(.fileReadCorruptFile) }
        turns = reader.turns
        segments = reader.segments.filter { $0.count >= 2 }
        guard !segments.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    }

    init(segments: [[WatchFix]]) {
        self.segments = segments
    }

    var start: WatchFix? { segments.first?.first }

    func distanceFromRoute(_ fix: WatchFix) -> Double? {
        var nearest: Double?
        for segment in segments {
            for (first, second) in zip(segment, segment.dropFirst()) {
                let a = first.distance(to: fix)
                let b = second.distance(to: fix)
                let length = first.distance(to: second)
                guard length > 0 else { continue }
                let projection = (a * a + length * length - b * b) / (2 * length)
                let distance = projection <= 0 ? a :
                    projection >= length ? b : sqrt(max(0, a * a - projection * projection))
                nearest = min(nearest ?? distance, distance)
            }
        }
        return nearest
    }
}

private final class GPXReader: NSObject, XMLParserDelegate {
    var segments: [[WatchFix]] = []
    var isGPX = false
    private var path: [String] = []
    var turns: [WatchRoute.Turn] = []
    private var label = ""
    private var points = 0

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(element)
        if path == ["gpx", "rte", "rtept", "name"] { label = "" }
        if path.count == 1 { isGPX = element == "gpx" }
        if path == ["gpx", "trk", "trkseg"] || path == ["gpx", "rte"] {
            segments.append([])
        }
        guard path == ["gpx", "trk", "trkseg", "trkpt"] || path == ["gpx", "rte", "rtept"] else { return }
        guard let latitude = attributes["lat"].flatMap(Double.init),
              let longitude = attributes["lon"].flatMap(Double.init) else {
            parser.abortParsing()
            return
        }
        let fix = WatchFix(latitude: latitude, longitude: longitude, date: .distantPast, accuracy: 0)
        guard fix.validCoordinate, points < 25_000 else {
            parser.abortParsing()
            return
        }
        segments[segments.count - 1].append(fix)
        points += 1
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if path == ["gpx", "rte", "rtept", "name"], label.count < 80 { label += string }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                qualifiedName: String?) {
        if path == ["gpx", "rte", "rtept", "name"], let point = segments.last?.last {
            let direction: WatchRoute.Turn.Direction?
            switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "turn left", "left": direction = .left
            case "turn right", "right": direction = .right
            case "straight", "continue straight": direction = .straight
            default: direction = nil
            }
            if let direction { turns.append(.init(point: point, direction: direction)) }
        }
        path.removeLast()
    }
}

struct WatchCoaching {
    var announcedSplits = 0
    var offRoute = false
    private var awayCount = 0
    private var turnIndex = 0
    private var paceBand: Int?
    private var heartZone: Int?
    private var nextPaceAlert = Date.distantPast
    private var nextHeartAlert = Date.distantPast

    static func zone(bpm: Double, maximum: Int) -> Int {
        let fraction = bpm / Double(maximum)
        return [0.6, 0.7, 0.8, 0.9].filter { fraction >= $0 }.count + 1
    }

    mutating func paceAlert(pace: Double, target: Double, at date: Date) -> Int? {
        let band = pace > target + 25 ? 1 : pace < target - 25 ? -1 : 0
        if band == 0 {
            paceBand = nil
            return nil
        }
        guard paceBand != band, date >= nextPaceAlert else { return nil }
        paceBand = band
        nextPaceAlert = date.addingTimeInterval(90)
        return band
    }

    mutating func zoneAlert(zone: Int, at date: Date) -> Bool {
        guard let heartZone else {
            self.heartZone = zone
            return false
        }
        guard heartZone != zone, date >= nextHeartAlert else { return false }
        self.heartZone = zone
        nextHeartAlert = date.addingTimeInterval(90)
        return true
    }

    mutating func turn(on route: WatchRoute, near fix: WatchFix) -> WatchRoute.Turn.Direction? {
        guard let turns = route.turns, turnIndex < turns.count else { return nil }
        guard let next = turns.indices.dropFirst(turnIndex).first(where: {
            turns[$0].point.distance(to: fix) <= 30
        }) else { return nil }
        turnIndex = next + 1
        return turns[next].direction
    }

    mutating func navigation(distance: Double, accuracy: Double) -> Bool {
        if distance < 25 + accuracy {
            offRoute = false
            awayCount = 0
        } else if distance > 40 + accuracy {
            awayCount += 1
        } else {
            awayCount = 0
        }
        guard awayCount >= 3, !offRoute else { return false }
        offRoute = true
        return true
    }
}
