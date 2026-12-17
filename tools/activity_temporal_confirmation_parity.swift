import Foundation

// Offline parity executable. Each input stream starts with a fresh gate.
@main
struct ActivityTemporalConfirmationParity {
    enum Label: String, Codable {
        case unknown
        case cycling
        case elliptical
        case rowing
    }

    struct Observation: Decodable {
        let joinsPrevious: Bool
        let baseline: Label
        let rescue: Label
    }

    struct Gate {
        private var previousElliptical = false

        mutating func observe(_ row: Observation) -> Label {
            let hasConfirmation = row.joinsPrevious && previousElliptical && row.rescue == .elliptical
            previousElliptical = row.rescue == .elliptical
            if row.baseline == .unknown && hasConfirmation {
                return .elliptical
            }
            return row.baseline
        }
    }

    static func main() throws {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let streams = try JSONDecoder().decode([String: [Observation]].self, from: data)
        let result = streams.mapValues { observations in
            var gate = Gate()
            return observations.map { gate.observe($0) }
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(result))
    }
}
