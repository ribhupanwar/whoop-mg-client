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
    }
}

struct BandBatteryGlyph: View {
    let battery: BandBatteryPresentation
    var charging = false
    var animateCharging = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if charging {
                Image(systemName: "battery.100percent.bolt")
                    .symbolEffect(.pulse, options: .repeating, isActive: animateCharging && !reduceMotion)
            } else if let percent = battery.percent {
                Image(systemName: "battery.\(batterySymbolLevel(for: percent))percent")
            } else {
                Image(systemName: "battery.0percent")
            }
        }
        .font(.body.weight(.semibold))
        .foregroundStyle(charging ? Color.appGood : battery.isLow ? Color.appWarn : Color.appMuted)
        .accessibilityHidden(true)
    }

    private func batterySymbolLevel(for percent: Int) -> Int {
        switch percent {
        case 1..<38: return 25
        case 38..<63: return 50
        case 63..<88: return 75
        case 88...100: return 100
        default: return 0
        }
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
                } catch is CancellationError {
                    return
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
