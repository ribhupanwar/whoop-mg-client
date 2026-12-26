// Standalone research replay only. No dependency from the STRAP app target.
import Foundation

struct Input: Decodable {
    let minute_start: Int64
    let observation_unix: [Int64]
    let sleep_windows, workout_windows: [[Int64]]?

    enum Keys: String, CodingKey { case minute_start, observation_unix, sleep_windows, workout_windows }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        minute_start = try c.decode(Int64.self, forKey: .minute_start)
        observation_unix = try c.decode([Int64].self, forKey: .observation_unix)
        sleep_windows = try c.decode([[Int64]]?.self, forKey: .sleep_windows)
        workout_windows = try c.decode([[Int64]]?.self, forKey: .workout_windows)
    }
}

struct InvalidInput: Error { let message: String; init(_ m: String) { message = m } }
let names = ["outside","sleep","workout","overlap"]

func validSecond(_ second: Int64) -> Bool { (0...Int64(UInt32.max)).contains(second) }

func windows(_ raw: [[Int64]]?) throws -> [ClosedRange<Int64>]? {
    try raw.map { list in try list.map { p in
        guard p.count == 2, validSecond(p[0]), validSecond(p[1]), p[0] <= p[1] else {
            throw InvalidInput("invalid inclusive window")
        }
        return p[0]...p[1]
    }}
}

func compare(_ input: Input) throws -> [String: Any] {
    let start = input.minute_start
    guard validSecond(start), start % 60 == 0 else { throw InvalidInput("invalid minute_start") }
    let seconds = Set(input.observation_unix)
    guard seconds.allSatisfy({ validSecond($0) && start <= $0 && $0 < start + 60 }) else {
        throw InvalidInput("observation outside minute")
    }
    var result: [String: Any] = ["observations": seconds.count, "unobserved": 60 - seconds.count]
    let sleepWindows = try windows(input.sleep_windows), workoutWindows = try windows(input.workout_windows)
    guard let sleep = sleepWindows, let workout = workoutWindows else {
        result["context"] = "unknown_windows"
        result["single_observed_context"] = NSNull()
        result["minute_start_assignment"] = NSNull()
        result["observed_assignment"] = NSNull()
        return result
    }
    func classify(_ s: Int64) -> String {
        switch (sleep.contains { $0.contains(s) }, workout.contains { $0.contains(s) }) {
        case (false,false): return "outside"
        case (true,false): return "sleep"
        case (false,true): return "workout"
        case (true,true): return "overlap"
        }
    }
    var old = Dictionary(uniqueKeysWithValues: names.map { ($0,0) }), new = old
    old[classify(start)] = seconds.count
    for s in seconds { new[classify(s), default: 0] += 1 }
    let active = names.filter { (new[$0] ?? 0) > 0 }
    result["context"] = active.isEmpty ? "no_observations" : active.count > 1 ? "mixed" : active[0]
    if active.count == 1, active[0] != "overlap" {
        result["single_observed_context"] = active[0]
    } else {
        result["single_observed_context"] = NSNull()
    }
    result["minute_start_assignment"] = old
    result["observed_assignment"] = new
    return result
}

var lineNumber = 0
while let line = readLine() {
    lineNumber += 1
    do {
        let input = try JSONDecoder().decode(Input.self, from: Data(line.utf8))
        let result = try JSONSerialization.data(withJSONObject: compare(input), options: [.sortedKeys])
        print(String(decoding: result, as: UTF8.self))
    } catch {
        FileHandle.standardError.write(Data("invalid observation input at line \(lineNumber): \(error)\n".utf8))
        exit(1)
    }
}
