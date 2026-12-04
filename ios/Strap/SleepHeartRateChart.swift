import SwiftUI

/// A timestamped plot: no line joins missing minute buckets.
struct SleepHeartRateChart: View {
    let session: SleepSession
    static func sanitizedIndices(_ points: [(unix: Int, bpm: Double)], start: Int, end: Int) -> [Int] {
        guard end > start else { return [] }
        return points.indices.filter { index in
            let point = points[index]
            return point.unix >= start && point.unix <= end
                && point.bpm.isFinite && point.bpm > 0
        }.sorted { a, b in
            if points[a].unix == points[b].unix { return a < b }
            return points[a].unix < points[b].unix
        }
    }

    /// Presentation only. Segment before reducing points so missing intervals
    /// cannot be connected. Preserve extrema and endpoints, including flat HR.
    /// Unlike the reported legacy decimator, zero-area buckets are not gaps.
    static func plotSegments(_ points: [(unix: Int, bpm: Double)], indices: [Int],
                             maxPointsPerSegment: Int = 320) -> [[Int]] {
        var segments: [[Int]] = []
        for index in indices {
            if let previous = segments.last?.last,
               Double(points[index].unix) - Double(points[previous].unix) <= 90 {
                segments[segments.count - 1].append(index)
            } else {
                segments.append([index])
            }
        }
        let cap = max(4, maxPointsPerSegment)
        return segments.map { segment in
            guard segment.count > cap else { return segment }
            let interior = segment.count - 2
            let buckets = (cap - 2) / 2
            var selected = [segment[0]]
            for bucket in 0..<buckets {
                let lo = 1 + bucket * interior / buckets
                let hi = 1 + (bucket + 1) * interior / buckets
                var minIndex = lo, maxIndex = lo
                for j in lo..<hi {
                    if points[segment[j]].bpm < points[segment[minIndex]].bpm { minIndex = j }
                    if points[segment[j]].bpm > points[segment[maxIndex]].bpm { maxIndex = j }
                }
                selected.append(segment[min(minIndex, maxIndex)])
                if minIndex != maxIndex { selected.append(segment[max(minIndex, maxIndex)]) }
            }
            selected.append(segment[segment.count - 1])
            return selected
        }
    }

    var body: some View {
        let points = session.heartRate.map { (unix: $0.unix, bpm: $0.bpm) }
        let indices = Self.sanitizedIndices(points, start: session.startUnix, end: session.endUnix)
        let low = min(30, floor((indices.map { points[$0].bpm }.min() ?? 30) - 2))
        let high = max(110, ceil((indices.map { points[$0].bpm }.max() ?? 110) + 2))
        let segments = Self.plotSegments(points, indices: indices)
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                VStack {
                    Text(String(format: "%.0f", high))
                    Spacer()
                    Text(String(format: "%.0f", (high + low) / 2))
                    Spacer()
                    Text(String(format: "%.0f", low))
                }
                .font(StrapTypography.body(9))
                .foregroundStyle(Color.appMuted)
                .frame(width: 25)
                GeometryReader { geometry in
                    ZStack {
                        Path { path in
                            for x in [CGFloat.zero, geometry.size.width] {
                                path.move(to: CGPoint(x: x, y: 0))
                                path.addLine(to: CGPoint(x: x, y: geometry.size.height))
                            }
                        }
                        .stroke(Color.appMuted.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        Path { path in
                            for fraction in [0.0, 0.5, 1.0] {
                                let y = geometry.size.height * CGFloat(fraction)
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                            }
                        }.stroke(Color.appLine, lineWidth: 1)
                        Path { path in
                            let span = max(1, Double(session.endUnix) - Double(session.startUnix))
                            for segment in segments {
                                for (offset, index) in segment.enumerated() {
                                    let point = points[index]
                                    let x = geometry.size.width * CGFloat((Double(point.unix) - Double(session.startUnix)) / span)
                                    let y = geometry.size.height * CGFloat(1 - (point.bpm - low) / max(1, high - low))
                                    let position = CGPoint(x: x, y: y)
                                    if offset == 0 { path.move(to: position) }
                                    else { path.addLine(to: position) }
                                }
                            }
                        }.stroke(Color.appSleep, lineWidth: 1.2)
                    }
                }
            }.frame(height: 160)
            HStack {
                Text(clock(session.startUnix))
                Spacer()
                Text(clock(session.endUnix))
            }
            .font(StrapTypography.metric(10))
            .foregroundStyle(Color.appFG)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep heart rate, \(clock(session.startUnix)) to \(clock(session.endUnix)), \(indices.count) in-window recorded minute buckets. Missing intervals are gaps.")
    }

    private func clock(_ unix: Int) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = .current
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(unix)))
    }
}
