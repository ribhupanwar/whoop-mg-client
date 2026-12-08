import SwiftUI

/// The complete letter appears before the surrounding arc begins to draw.
/// These reveal thresholds are independent motion choices, not vendor timings.
struct HomeRefreshReveal {
    let glyphOpacity: Double
    let arcFraction: Double

    init(active: Bool, pullProgress: Double) {
        let progress = pullProgress.isFinite ? min(1, max(0, pullProgress)) : 0
        glyphOpacity = active ? 1 : min(1, max(0, (progress - 0.10) / 0.20))
        arcFraction = active ? Double(HomeRefreshConstants.arcTrimFraction)
            : min(1, max(0, (progress - 0.35) / 0.65)) * Double(HomeRefreshConstants.arcTrimFraction)
    }
}

/// A simple independently drawn W, fitted to its own frame including its stroke.
/// The glyph is never trimmed or clipped by the pull-to-refresh progress.
struct HomeRefreshMonogram: Shape {
    var strokeWidth: CGFloat = HomeRefreshConstants.glyphStrokeWidth

    func path(in rect: CGRect) -> Path {
        let inset = min(max(0, strokeWidth / 2), min(rect.width, rect.height) / 2)
        let bounds = rect.insetBy(dx: inset, dy: inset)
        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.minY))
        path.addLine(to: CGPoint(x: bounds.minX + bounds.width * 0.25, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.26))
        path.addLine(to: CGPoint(x: bounds.minX + bounds.width * 0.75, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY))
        return path
    }
}

/// Shared drawing for the live Home indicator and isolated native visual fixtures.
struct HomeRefreshGlyph: View {
    let reveal: HomeRefreshReveal
    var angle: Double = HomeRefreshConstants.arcGapStartAngleDegrees

    var body: some View {
        ZStack {
            if reveal.arcFraction > 0 {
                Circle()
                    .strokeBorder(Color.appRingTrack,
                                  lineWidth: HomeRefreshConstants.arcStrokeWidth)
                    .opacity(min(1, reveal.arcFraction / 0.20))
                Circle()
                    .trim(from: 0, to: reveal.arcFraction)
                    .stroke(Color.appFG.opacity(0.90),
                            style: StrokeStyle(lineWidth: HomeRefreshConstants.arcStrokeWidth, lineCap: .round))
                    .padding(HomeRefreshConstants.arcStrokeWidth / 2)
                    .rotationEffect(.degrees(angle))
            }

            HomeRefreshMonogram()
                .stroke(Color.appFG,
                        style: StrokeStyle(lineWidth: HomeRefreshConstants.glyphStrokeWidth,
                                           lineCap: .round, lineJoin: .round))
                .frame(width: HomeRefreshConstants.glyphSize, height: HomeRefreshConstants.glyphHeight)
                .opacity(reveal.glyphOpacity)
        }
        .frame(width: HomeRefreshConstants.diameter, height: HomeRefreshConstants.diameter)
        .accessibilityHidden(true)
    }
}
