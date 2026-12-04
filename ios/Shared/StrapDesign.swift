import Foundation

/// Platform-neutral visual tokens for STRAP surfaces, controls and biometric displays.
enum StrapDesign {
    enum Palette {
        static let canvas: UInt32 = 0x10171C
        static let surface: UInt32 = 0x1C2830
        static let raised: UInt32 = 0x2A3943
        static let border: UInt32 = 0x40616C
        static let text: UInt32 = 0xF0F8FA
        static let secondary: UInt32 = 0xABBCC5
        static let accent: UInt32 = 0x60D8CC
        static let positive: UInt32 = 0x7BDC9E
        static let caution: UInt32 = 0xF4CC78
        static let critical: UInt32 = 0xFA8E91
        static let sleep: UInt32 = 0xAAC0FC
    }

    enum Layout {
        static let compactSpacing: CGFloat = 4
        static let itemSpacing: CGFloat = 8
        static let cardInset: CGFloat = 16
        static let cardRadius: CGFloat = 18
        static let minimumTarget: CGFloat = 44
    }
}
