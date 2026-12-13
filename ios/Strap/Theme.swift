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

    static func adaptive(dark: UInt32, light: UInt32, darkOpacity: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let isLight = traits.userInterfaceStyle == .light
            let rgb = isLight ? light : dark
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: isLight ? 1 : darkOpacity)
        })
    }

    static let appCanvasTop = Color.adaptive(dark: StrapDesign.Palette.canvasTop, light: 0xDCEDEB)
    static let appCanvasMid = Color.adaptive(dark: StrapDesign.Palette.canvasMid, light: 0xEDF4F4)
    static let appBG = Color.adaptive(dark: StrapDesign.Palette.canvas, light: 0xF3F7F8)
    static let appSurface = Color.adaptive(dark: StrapDesign.Palette.surface, light: 0xFFFFFF)
    static let appRaised = Color.adaptive(dark: StrapDesign.Palette.raised, light: 0xE2ECEE)
    static let appCardBorder = Color.adaptive(dark: StrapDesign.Palette.border, light: 0xAFC3C8)
    static let appLine = appCardBorder.opacity(0.55)
    static let appFG = Color.adaptive(dark: StrapDesign.Palette.text, light: 0x17282F)
    static let appMuted = Color.adaptive(dark: StrapDesign.Palette.secondary, light: 0x4B626B)

    static let appSleep = Color.adaptive(dark: StrapDesign.Palette.sleep, light: 0x415995)
    static let appSleepAwake = Color.adaptive(dark: StrapDesign.Palette.awake, light: 0x5B6266)
    static let appSleepLight = Color.adaptive(dark: StrapDesign.Palette.light, light: 0x6253AA)
    static let appSleepDeep = Color.adaptive(dark: StrapDesign.Palette.deep, light: 0xA139A1)
    static let appSleepREM = Color.adaptive(dark: StrapDesign.Palette.rem, light: 0x7834A8)
    static let appSleepUnclassified = appMuted
    static let appRecoveryGreen = Color.adaptive(dark: StrapDesign.Palette.recoveryGreen, light: 0x13764E)
    static let appRecoveryYellow = Color.adaptive(dark: StrapDesign.Palette.recoveryYellow, light: 0x7C5B09)
    static let appRecoveryRed = Color.adaptive(dark: StrapDesign.Palette.recoveryRed, light: 0xAD3546)
    static let appGood = Color.adaptive(dark: StrapDesign.Palette.positive, light: 0x13764E)
    static let appWarn = appRecoveryYellow
    static let appHigh = appRecoveryRed
    static let appAccent = Color.adaptive(dark: StrapDesign.Palette.accent, light: 0x006B63)
    static let appStrain = Color.adaptive(dark: StrapDesign.Palette.strain, light: 0x0F6099)
    static let appRingTrack = Color.adaptive(dark: StrapDesign.Palette.track, light: 0xD6E1E6)
    static let appChartGrid = Color.adaptive(dark: StrapDesign.Palette.chartGrid, light: 0x90A2AB)
    static let appHealthspanAccent = Color.adaptive(dark: StrapDesign.Palette.healthspanAccent, light: 0x147B8B)
    // The orb keeps its dark artwork in both appearances.
    static let appHealthspanText = Color(hex: StrapDesign.Palette.healthspanText)

    static let healthMonitorGood = appGood
    static let appGoodChipBG = Color.adaptive(dark: 0x1F382E, light: 0xDEF1E8)
    static let appDemoFlagBG = Color.adaptive(dark: 0x3D2F20, light: 0xFFF0D8)
    static let appButtonFill = appRaised
    static let appNavBarBG = appSurface
    // Dec 12 owner WHOOP screenshots (normalized 707 x 1536, sRGB pixel samples).
    // Public guide defines semantic colors; these are presentation-only samples.
    static let appCustomizeStart = Color(hex: 0xFA9A92)
    static let appCustomizeEnd = Color(hex: 0xB437F6)
    static let appDayReviewLeading = Color.adaptive(dark: 0x322D56, light: 0xE9E5F6)
    static let appDayReviewMiddle = Color.adaptive(dark: 0x2C3A55, light: 0xE5EBF6)
    static let appDayReviewTrailing = Color.adaptive(dark: 0x234754, light: 0xDFEEF3)
    static let appDayReviewIcon = Color.adaptive(dark: 0xA6A6BD, light: 0x625884)
    static let appDashboardSecondary = Color.adaptive(dark: 0x969C9E, light: 0x4B626B)
    static let appDashboardUnfavourable = Color.adaptive(dark: 0xFFB43B, light: 0x80510C)
    static let appHomeStickyTop = Color.adaptive(dark: 0x242F34, light: 0xDCEDEB)
    // Blends to the measured card grays, from #353D40 near the top
    // through #303539 and down to #282C2F.
    static let appCanvasCard = Color.adaptive(dark: 0xF8F8F8, light: 0xF2F6F7, darkOpacity: 0.103)
    static let appCanvasControl = Color.adaptive(dark: 0xFFFFFF, light: 0xDDE8EA, darkOpacity: 0.10)
    static let appHomeHeaderBottom = Color.adaptive(dark: 0x212B30, light: 0xE8EDF0)
    // Home-specific presentation colors. Keep the shared metric palette intact.
    static let appActivityTime = Color.adaptive(dark: 0xA2A7AA, light: 0x4B626B)
    static let appNavGlassTop = Color.adaptive(dark: 0x293741, light: 0xE2ECEE)
    static let appNavGlassBottom = Color.adaptive(dark: 0x1B252C, light: 0xF3F7F8)
    static let appHomeBottomFade = Color.adaptive(dark: 0x030303, light: 0xF3F7F8)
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
    static let dashboardRowSpacing: CGFloat = 12
    static let dashboardRowRadius = controlRadius

    static let navHeight = StrapDesign.Navigation.height
    static let navInset: CGFloat = 10
    static let navIconSize = StrapDesign.Navigation.iconSize
    static let navBorder: CGFloat = 1
    static let coachSheetFraction: CGFloat = 0.72
    static let sheetRadius: CGFloat = 24

    static let heroRingDiameter: CGFloat = StrapDesign.Ring.compactDiameter
    static let detailRingDiameter: CGFloat = 104
    static let ringStrokeWidth: CGFloat = StrapDesign.Ring.compactStroke
    static let ringGap = StrapDesign.Ring.spacing
    static let heroMetricFontSize: CGFloat = StrapDesign.Ring.valueSize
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
    static let sleepDistributionTrackHeight: CGFloat = 15
    static let sleepStageBadgeDiameter: CGFloat = 24
    static let sleepMainHeartRatePlotHeight: CGFloat = 160
    static let sleepHeartRateAxisWidth: CGFloat = 26
}

enum StrapMotion {
    static let selection = Animation.easeOut(duration: StrapDesign.Motion.selectionSeconds)
    static let indicator = Animation.easeInOut(duration: StrapDesign.Motion.valueSeconds)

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

enum StrapPreviewClock {
    /// Stable dates for simulator screenshot fixtures only. Live views always
    /// use wall-clock time, including when a capture flag is accidentally set.
    static func now(isPreview: Bool) -> Date {
        #if DEBUG
        if isPreview && StrapMotion.capturingFixture {
            return Date(timeIntervalSince1970: 1_796_083_200) // 2026-12-01 00:00 UTC
        }
        #endif
        return Date()
    }
}

extension LinearGradient {
    static var appCard: LinearGradient {
        LinearGradient(colors: [.appRaised, .appSurface, .appSurface],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var dashboardCard: LinearGradient {
        LinearGradient(colors: [
            Color.adaptive(dark: 0x343A3E, light: 0xFAFCFC),
            Color.adaptive(dark: 0x292D30, light: 0xEDF3F4)
        ], startPoint: .top, endPoint: .bottom)
    }

    static var appCanvas: LinearGradient {
        LinearGradient(stops: [
            .init(color: .appCanvasTop, location: 0),
            .init(color: .appCanvasMid, location: 0.36),
            .init(color: .appBG, location: 0.82)
        ], startPoint: .top, endPoint: .bottom)
    }

    // Home-only canvas calibrated to the current screenshots. Keep Health and
    // the global palette independent of scroll/navigation presentation.
    static var appHomeCanvas: LinearGradient {
        LinearGradient(stops: [
            .init(color: Color.adaptive(dark: 0x263036, light: 0xDCEDEB), location: 0),
            .init(color: .appHomeStickyTop, location: 0.065),
            .init(color: .appHomeHeaderBottom, location: 0.156),
            .init(color: Color.adaptive(dark: 0x1F272B, light: 0xE9EEF1), location: 0.195),
            .init(color: Color.adaptive(dark: 0x181E23, light: 0xEDF4F4), location: 0.39),
            .init(color: Color.adaptive(dark: 0x13171A, light: 0xF1F6F6), location: 0.65),
            .init(color: Color.adaptive(dark: 0x0E1313, light: 0xF3F7F8), location: 0.88),
            .init(color: .appHomeBottomFade, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    static var appDeepCanvas: LinearGradient {
        LinearGradient(stops: [
            .init(color: Color.adaptive(dark: 0x293137, light: 0xDCEDEB), location: 0),
            .init(color: Color.adaptive(dark: 0x252D33, light: 0xE4EBEE), location: 0.105),
            .init(color: Color.adaptive(dark: 0x232A30, light: 0xE8EDF0), location: 0.156),
            .init(color: Color.adaptive(dark: 0x21282D, light: 0xE9EEF1), location: 0.195),
            .init(color: Color.adaptive(dark: 0x1C2227, light: 0xEBF1F2), location: 0.3125),
            .init(color: Color.adaptive(dark: 0x171C20, light: 0xEDF4F4), location: 0.43),
            .init(color: Color.adaptive(dark: 0x14181B, light: 0xEFF5F5), location: 0.547),
            .init(color: Color.adaptive(dark: 0x13171A, light: 0xF1F6F6), location: 0.625),
            .init(color: Color.adaptive(dark: 0x121518, light: 0xF3F7F8), location: 0.742),
            .init(color: Color.adaptive(dark: 0x101417, light: 0xF3F7F8), location: 0.844),
            .init(color: Color.adaptive(dark: 0x101314, light: 0xF3F7F8), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}
