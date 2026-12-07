import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: 1.0
        )
    }

    static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .light ? light : dark
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let appCanvasTop = Color.adaptive(dark: 0x243842, light: 0xDCEDEB)
    static let appCanvasMid = Color.adaptive(dark: 0x18262E, light: 0xEDF4F4)
    static let appBG = Color.adaptive(dark: StrapDesign.Palette.canvas, light: 0xF3F7F8)
    static let appSurface = Color.adaptive(dark: StrapDesign.Palette.surface, light: 0xFFFFFF)
    static let appRaised = Color.adaptive(dark: StrapDesign.Palette.raised, light: 0xE2ECEE)
    static let appCardBorder = Color.adaptive(dark: StrapDesign.Palette.border, light: 0xAFC3C8)
    static let appLine = appCardBorder.opacity(0.55)
    static let appFG = Color.adaptive(dark: StrapDesign.Palette.text, light: 0x17282F)
    static let appMuted = Color.adaptive(dark: StrapDesign.Palette.secondary, light: 0x4B626B)

    static let appSleep = Color.adaptive(dark: StrapDesign.Palette.sleep, light: 0x415995)
    static let appSleepAwake = Color.adaptive(dark: 0xF1B09A, light: 0x9E422B)
    static let appSleepLight = Color.adaptive(dark: 0xACC8F7, light: 0x4D69A4)
    static let appSleepDeep = Color.adaptive(dark: 0xA39BFF, light: 0x5143B5)
    static let appSleepREM = Color.adaptive(dark: 0xE5ACED, light: 0x833B8F)
    static let appSleepUnclassified = appMuted
    static let appRecoveryGreen = Color.adaptive(dark: StrapDesign.Palette.positive, light: 0x13764E)
    static let appRecoveryYellow = Color.adaptive(dark: StrapDesign.Palette.caution, light: 0x7C5B09)
    static let appRecoveryRed = Color.adaptive(dark: StrapDesign.Palette.critical, light: 0xAD3546)
    static let appGood = appRecoveryGreen
    static let appWarn = appRecoveryYellow
    static let appHigh = appRecoveryRed
    static let appAccent = Color.adaptive(dark: StrapDesign.Palette.accent, light: 0x006B63)
    static let appStrain = Color.adaptive(dark: 0x65BFFA, light: 0x0F6099)
    static let appRingTrack = appRaised

    static let healthMonitorGood = appGood
    static let appGoodChipBG = Color.adaptive(dark: 0x1F382E, light: 0xDEF1E8)
    static let appDemoFlagBG = Color.adaptive(dark: 0x3D2F20, light: 0xFFF0D8)
    static let appButtonFill = appRaised
    static let appNavBarBG = appSurface
    static let appCustomizeStart = Color(hex: 0xFF9E80)
    static let appCustomizeEnd = Color(hex: 0x8E24AA)
}

enum AppLayout {
    static let screenInset = StrapDesign.Layout.cardInset
    static let screenTop: CGFloat = 12
    static let screenBottom: CGFloat = 28
    static let cardInset = StrapDesign.Layout.cardInset
    static let cardRadius = StrapDesign.Layout.cardRadius
    static let cardSpacing: CGFloat = 14
    static let metricRadius: CGFloat = 15
    static let controlRadius: CGFloat = 12
    static let actionMinHeight = StrapDesign.Layout.minimumTarget
    static let cardStroke: CGFloat = 1

    static let dashboardRowHeight: CGFloat = 60
    static let dashboardRowSpacing: CGFloat = 10
    static let dashboardRowRadius = controlRadius

    static let navHeight: CGFloat = 52
    static let navInset: CGFloat = 10
    static let navIconSize: CGFloat = 19
    static let navBorder: CGFloat = 1
    static let coachSheetFraction: CGFloat = 0.72
    static let sheetRadius: CGFloat = 24

    static let heroRingDiameter: CGFloat = 84
    static let detailRingDiameter: CGFloat = 104
    static let ringStrokeWidth: CGFloat = 6
    static let ringGap = StrapDesign.Layout.itemSpacing
    static let heroMetricFontSize: CGFloat = 26
    static let percentSignScale: CGFloat = 0.70

    static let chartPlotHeight: CGFloat = 120
    static let chartAxisWidth: CGFloat = 26
    static let chartAxisHeight: CGFloat = 14
    static let sleepSummaryRingDiameter: CGFloat = 108
    static let sleepSummaryRingStroke: CGFloat = 8
    static let sleepChartAxisWidth: CGFloat = 54
    static let sleepChartAxisGap: CGFloat = 8
    static let sleepStageRowHeight: CGFloat = 24
    static let sleepHeartRatePlotHeight: CGFloat = 144
    static let sleepStageTrackHeight: CGFloat = 8
}

enum StrapMotion {
    static let selection = Animation.easeOut(duration: 0.18)
    static let indicator = Animation.easeInOut(duration: 0.32)

    static let capturingFixture: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--visual-capture")
        #else
        false
        #endif
    }()
}

enum StrapFeedback {
    @MainActor static func selection() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

extension LinearGradient {
    static var appCard: LinearGradient {
        LinearGradient(colors: [.appRaised, .appSurface, .appSurface],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var dashboardCard: LinearGradient { .appCard }

    static var appCanvas: LinearGradient {
        LinearGradient(stops: [
            .init(color: .appCanvasTop, location: 0),
            .init(color: .appCanvasMid, location: 0.36),
            .init(color: .appBG, location: 0.82)
        ], startPoint: .top, endPoint: .bottom)
    }
}
