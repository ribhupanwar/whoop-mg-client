import Foundation

/// STRAP Design System V3. Presentation tokens only; never metric thresholds.
/// Score colors follow WHOOP's public design guide. Stage colors and charcoal
/// surfaces restore the owner's earlier STRAP reference; exact 5.81 pixels are
/// not implied by these independent, platform-native components.
enum StrapDesign {
    enum Palette {
        static let canvasTop: UInt32 = 0x283339
        static let canvasMid: UInt32 = 0x191F23
        static let canvas: UInt32 = 0x101518
        static let surface: UInt32 = 0x202528
        static let raised: UInt32 = 0x2C2F34
        static let border: UInt32 = 0x3B4247
        static let text: UInt32 = 0xF5F6F7
        static let secondary: UInt32 = 0xA7AFB5
        static let tertiary: UInt32 = 0x737D84
        static let accent: UInt32 = 0x67AEE6
        static let positive: UInt32 = 0x00F19F
        static let caution: UInt32 = 0xFFDE00
        static let critical: UInt32 = 0xFF0026
        static let recoveryGreen: UInt32 = 0x16EC06
        static let recoveryYellow: UInt32 = 0xFFDE00
        static let recoveryRed: UInt32 = 0xFF0026
        static let strain: UInt32 = 0x0093E7
        static let sleep: UInt32 = 0x7BA1BB
        static let awake: UInt32 = 0xC9C9C9
        static let light: UInt32 = 0xA4A3F1
        static let deep: UInt32 = 0xFA96F9
        static let rem: UInt32 = 0xAA5CEA
        static let track: UInt32 = 0x353D40
        static let chartGrid: UInt32 = 0x4B555C
        static let healthspanAccent: UInt32 = 0x54D7E9
        static let healthspanText: UInt32 = 0x9DE5F0
    }

    enum Layout {
        static let compactSpacing: CGFloat = 4
        static let itemSpacing: CGFloat = 8
        static let cardInset: CGFloat = 16
        static let cardRadius: CGFloat = 12
        static let minimumTarget: CGFloat = 44
    }

    enum Ring {
        // Preserve the last pre-redesign STRAP geometry. The historical 104/8
        // proposal was superseded; no same-device 5.81 reference proves it.
        static let compactDiameter: CGFloat = 84
        static let compactStroke: CGFloat = 6
        static let spacing: CGFloat = 8
        static let valueSize: CGFloat = 26
        static let labelSize: CGFloat = 11
        static let detailDiameter: CGFloat = 180
        static let detailStroke: CGFloat = 12
        static let detailValueSize: CGFloat = 48

        // Owner-provided native-size dark screenshot: 1320 px wide. At 3x,
        // its 440 pt viewport has 408 pt of content within the 16 pt insets.
        // Only the Home and score-detail roles opt in; other ring users keep
        // their existing tokens. Scale down to fit smaller screens, not up
        // beyond the measured reference on large screens.
        static let referenceContentWidth: CGFloat = 408
        // The updated morning Home photo measures about 108px across at 589px wide.
        static let referenceHomeDiameter: CGFloat = 81
        static let referenceHomeStroke: CGFloat = 6
        static let referenceHomeColumnSpacing: CGFloat = 2
        static let referenceHomeValueSize: CGFloat = 26
        static let referenceDetailDiameter: CGFloat = 260
        static let referenceDetailStroke: CGFloat = 16
        static let referenceDetailValueSize: CGFloat = 68

        static func referenceScale(contentWidth: CGFloat) -> CGFloat {
            guard contentWidth.isFinite, contentWidth > 0 else { return 1 }
            return min(1, contentWidth / referenceContentWidth)
        }

        static func homeDiameter(contentWidth: CGFloat) -> CGFloat {
            referenceHomeDiameter * referenceScale(contentWidth: contentWidth)
        }

        static func scoreDetailDiameter(contentWidth: CGFloat) -> CGFloat {
            referenceDetailDiameter * referenceScale(contentWidth: contentWidth)
        }
    }

    enum Navigation {
        static let height: CGFloat = 58
        static let iconSize: CGFloat = 22
        static let inset: CGFloat = 11
        static let spacing: CGFloat = 12
        static let pillRadius: CGFloat = 24
        static let coachSize: CGFloat = 58
        static let coachRadius: CGFloat = 23
        // The owner-provided 1320 x 2868 reference is a 440-point viewport
        // with a roughly 64-point-high floating capsule and Coach control.
        // Keep compact hit targets and cap growth at the reference size.
        static let referenceViewportWidth: CGFloat = 440
        static let referenceHeight: CGFloat = 64

        static func referenceBarHeight(viewportWidth: CGFloat) -> CGFloat {
            guard viewportWidth.isFinite, viewportWidth > 0 else { return height }
            return max(height, min(referenceHeight,
                                   referenceHeight * viewportWidth / referenceViewportWidth))
        }
    }

    enum Chart {
        static let lineWidth: CGFloat = 1.5
        static let selectedLineWidth: CGFloat = 1
        static let gridLineWidth: CGFloat = 0.5
        static let gridOpacity: Double = 0.22
        static let fillOpacity: Double = 0.18
        static let selectedMarkerDiameter: CGFloat = 6
        static let axisFontSize: CGFloat = 10
        static let plotHeight: CGFloat = 144
    }

    enum Motion {
        // Native interaction choices, not measured WHOOP timing claims.
        static let selectionSeconds: Double = 0.18
        static let presentationSeconds: Double = 0.28
        static let valueSeconds: Double = 0.32
    }
}
