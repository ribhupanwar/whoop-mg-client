import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct WatchRoute: Codable {
    let segments: [[WatchFix]]

    init(gpx data: Data) throws {
        guard data.count <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let reader = GPXReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.isGPX else { throw CocoaError(.fileReadCorruptFile) }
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
    private var points = 0

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        path.append(element)
        if path.count == 1 { isGPX = element == "gpx" }
        if path == ["gpx", "trk", "trkseg"] || path == ["gpx", "rte"] {
            segments.append([])
        }
        guard path == ["gpx", "trk", "trkseg", "trkpt"] || path == ["gpx", "rte", "rtept"],
              let latitude = attributes["lat"].flatMap(Double.init),
              let longitude = attributes["lon"].flatMap(Double.init) else { return }
        let fix = WatchFix(latitude: latitude, longitude: longitude, date: .distantPast, accuracy: 0)
        guard fix.validCoordinate, points < 25_000 else {
            parser.abortParsing()
            return
        }
        segments[segments.count - 1].append(fix)
        points += 1
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
                qualifiedName: String?) {
        path.removeLast()
    }
}

struct WatchCoaching {
    var announcedSplits = 0
    var offRoute = false
    private var awayCount = 0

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
