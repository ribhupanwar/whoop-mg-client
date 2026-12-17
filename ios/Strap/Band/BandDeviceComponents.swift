import SwiftUI

extension BandConnectionPresentation {
    var tint: Color {
        switch self {
        case .ready: return .appGood
        case .failed, .permissionDenied: return .appHigh
        case .bluetoothOff, .unavailable: return .appWarn
        case _ where inProgress: return .appAccent
        default: return .appMuted
        }
    }

    var symbol: String {
        switch self {
        case .ready: return "checkmark.circle.fill"
        case .failed, .permissionDenied: return "exclamationmark.circle"
        case .bluetoothOff, .unavailable: return "antenna.radiowaves.left.and.right.slash"
        case .reconnecting, .synchronizing: return "arrow.trianglehead.clockwise"
        case .unpaired, .disconnected: return "link"
        case .awaitingSystemPairing: return "lock.shield"
        case .authenticating: return "checkmark.shield"
        default: return "antenna.radiowaves.left.and.right"
        }
    }
}

struct BandConnectionIndicator: View {
    let connection: BandConnectionPresentation

    var body: some View {
        Label(connection.title, systemImage: connection.symbol)
            .font(StrapTypography.body(14, weight: .semibold))
            .foregroundStyle(connection.tint)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(connection.title)
    }
}

struct BandBatteryGlyph: View {
    let battery: BandBatteryPresentation
    var charging = false
    var animateCharging = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 21

    private var pulses: Bool {
        charging && animateCharging && !reduceMotion && !StrapMotion.capturingFixture
    }

    private var fillColor: Color {
        if charging { return .appGood }
        guard battery.isCurrent else { return .appMuted }
        if battery.isLow {
            return (battery.percent ?? 100) < 10 ? .appHigh : .appWarn
        }
        return .appFG
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !pulses)) { clock in
            let phase = clock.date.timeIntervalSinceReferenceDate * .pi
            let boltOpacity = pulses ? 0.75 + 0.25 * sin(phase) : 1.0

            Canvas { context, size in
                let geometry = BandBatteryGlyphGeometry(size: size)
                let border = Color.appFG.opacity(battery.isCurrent || charging ? 0.48 : 0.30)
                context.stroke(
                    RoundedRectangle(cornerRadius: geometry.cornerRadius)
                        .path(in: geometry.body.insetBy(dx: geometry.stroke / 2, dy: geometry.stroke / 2)),
                    with: .color(border), lineWidth: geometry.stroke
                )
                context.fill(
                    RoundedRectangle(cornerRadius: geometry.stroke)
                        .path(in: geometry.terminal),
                    with: .color(border)
                )

                if let fill = geometry.fill(for: battery.percent) {
                    if fill.width > 0 {
                        context.fill(
                            RoundedRectangle(cornerRadius: min(geometry.fillRadius, fill.width / 2))
                                .path(in: fill),
                            with: .color(fillColor.opacity(battery.isCurrent || charging ? 1 : 0.45))
                        )
                    }
                } else {
                    // Unknown is a dash, while a genuinely reported 0% is empty.
                    var dash = Path()
                    dash.move(to: CGPoint(x: geometry.body.midX - 2 * geometry.scale, y: geometry.body.midY))
                    dash.addLine(to: CGPoint(x: geometry.body.midX + 2 * geometry.scale, y: geometry.body.midY))
                    context.stroke(dash, with: .color(Color.appMuted),
                                   style: StrokeStyle(lineWidth: geometry.stroke, lineCap: .round))
                }

                if charging {
                    let bolt = geometry.chargingBolt
                    // The outline keeps the bolt legible over any actual fill level.
                    context.stroke(bolt, with: .color(Color.appBG),
                                   style: StrokeStyle(lineWidth: 1.4 * geometry.scale, lineJoin: .round))
                    context.fill(bolt, with: .color(Color.appFG.opacity(boltOpacity)))
                }
            }
        }
        .frame(width: width, height: width / 2)
        .accessibilityHidden(true)
    }
}

/// Home uses a wearable silhouette rather than the detailed battery gauge.
/// Independently drawn outline; the percent remains real telemetry in the
/// adjacent label, with a bolt only when charging is actually observed.
struct HomeBandStatusGlyph: View {
    let battery: BandBatteryPresentation
    let connection: BandConnectionPresentation
    let charging: Bool
    // Ref: IMG_3302, 3x home header. Taller and narrower than the
    // previous outline; the status remains sourced from the connection state.
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 26

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { context, bounds in
                let sx = bounds.width / 22
                let sy = bounds.height / 26
                func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x * sx, y: y * sy)
                }
                let outline = Path { p in
                    // Slim, angled wearable silhouette. Separate the sensor
                    // face from the strap and leave room for the status dot.
                    p.move(to: pt(17.2, 2))
                    p.addLine(to: pt(8.2, 2))
                    p.addCurve(to: pt(2.5, 15.5), control1: pt(4.7, 3), control2: pt(2.8, 9))
                    p.addCurve(to: pt(7.0, 23.5), control1: pt(2.2, 21), control2: pt(4.1, 23.5))
                    p.addLine(to: pt(14.2, 23.5))
                    p.addCurve(to: pt(19.2, 10.8), control1: pt(17.8, 23.3), control2: pt(19.0, 15.2))
                    p.move(to: pt(16.9, 2.3))
                    p.addCurve(to: pt(12.7, 18.3), control1: pt(13.7, 5.3), control2: pt(12.2, 12.5))
                    p.addQuadCurve(to: pt(14.2, 23.1), control: pt(12.9, 21.7))
                }
                let ink: Color = battery.isCurrent || charging ? .appFG : .appMuted
                context.stroke(outline, with: .color(ink),
                               style: StrokeStyle(lineWidth: 1.2 * min(sx, sy),
                                                  lineCap: .round, lineJoin: .round))
                if !charging {
                    let seam = Path { p in
                        p.move(to: pt(3.2, 18.1))
                        p.addLine(to: pt(10.6, 18.1))
                    }
                    context.stroke(seam, with: .color(ink),
                                   style: StrokeStyle(lineWidth: 1.15 * min(sx, sy), lineCap: .round))
                }
            }
            if charging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: height * 0.40, weight: .semibold))
                    .foregroundStyle(Color.appGood)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.trailing, height * 0.20)
            }
            Circle()
                .fill(connection.tint)
                .frame(width: height * 0.20, height: height * 0.20)
                .padding(.top, height * 0.13)
        }
        .frame(width: height * 20 / 26, height: height)
        .accessibilityHidden(true)
    }
}

/// Independently constructed vector geometry. Dimensions are presentation choices,
/// not recovered vendor assets or a verified WHOOP 5.81.0 measurement.
struct BandBatteryGlyphGeometry {
    let scale: CGFloat
    let body: CGRect
    let terminal: CGRect
    let interior: CGRect

    var stroke: CGFloat { scale }
    var cornerRadius: CGFloat { 2.5 * scale }
    var fillRadius: CGFloat { 1.5 * scale }

    init(size: CGSize) {
        scale = max(0, min(size.width / 21, size.height / 10.5))
        let x = (size.width - 21 * scale) / 2
        let y = (size.height - 10.5 * scale) / 2
        body = CGRect(x: x, y: y, width: 19 * scale, height: 10.5 * scale)
        terminal = CGRect(x: x + 19.5 * scale, y: y + 3.25 * scale,
                          width: 1.5 * scale, height: 4 * scale)
        interior = CGRect(x: x + 1.5 * scale, y: y + 1.5 * scale,
                          width: 16 * scale, height: 7.5 * scale)
    }

    func fill(for percent: Int?) -> CGRect? {
        guard let percent else { return nil }
        return CGRect(x: interior.minX, y: interior.minY,
                      width: interior.width * CGFloat(min(100, max(0, percent))) / 100,
                      height: interior.height)
    }

    var chargingBolt: Path {
        let center = body.midX
        let top = body.minY
        var path = Path()
        path.move(to: CGPoint(x: center + 1.1 * scale, y: top + 1.4 * scale))
        path.addLine(to: CGPoint(x: center - 2.4 * scale, y: top + 5.8 * scale))
        path.addLine(to: CGPoint(x: center - 0.3 * scale, y: top + 5.8 * scale))
        path.addLine(to: CGPoint(x: center - 1.1 * scale, y: top + 9.1 * scale))
        path.addLine(to: CGPoint(x: center + 2.4 * scale, y: top + 4.7 * scale))
        path.addLine(to: CGPoint(x: center + 0.3 * scale, y: top + 4.7 * scale))
        path.closeSubpath()
        return path
    }
}

/// Update freshness at the expiry boundary without polling or issuing another BLE read.
struct BandBatteryReading<Content: View>: View {
    let band: BandLink
    @ViewBuilder let content: (BandBatteryPresentation) -> Content
    @State private var lastExpiry = Date.distantPast

    var body: some View {
        let reading = band.batteryPresentation(at: max(Date(), lastExpiry))
        content(reading)
            .task(id: reading.isCurrent ? reading.currentUntil : nil) {
                guard reading.isCurrent, let expires = reading.currentUntil else { return }
                do {
                    try await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)))
                    lastExpiry = Date()
                } catch {
                    return
                }
            }
    }
}

struct BandDevicePanel<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: StrapDesign.Layout.itemSpacing) { content }
        }
    }
}
