import SwiftUI
import UIKit

enum StrapTypography {
    /// No commercial data in public IPA. Use the owner's locally installed
    /// exact PostScript faces when available, otherwise retain system fallback.
    static let headingTracking: CGFloat = 1.0

    static func bodyCandidates(_ weight: Font.Weight) -> [String] {
        switch weight {
        case .ultraLight, .thin, .light: return ["ProximaNova-Light", "ProximaNova-Regular"]
        case .medium: return ["ProximaNova-Medium", "ProximaNova-Regular"]
        case .semibold: return ["ProximaNova-Semibold", "ProximaNova-Bold"]
        case .bold, .heavy, .black: return ["ProximaNova-Bold"]
        default: return ["ProximaNova-Regular"]
        }
    }

    static func metricCandidates(_ weight: Font.Weight) -> [String] {
        switch weight {
        case .ultraLight, .thin, .light: return ["DINPro-Light", "DINPro-Regular"]
        case .regular: return ["DINPro-Regular"]
        case .medium: return ["DINPro-Medium", "DINPro-Regular"]
        default: return ["DINPro-Bold", "DINPro-Medium"]
        }
    }

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let name = PrivateTypography.firstAvailable(bodyCandidates(weight), available: PrivateTypography.activeNames) {
            return .custom(name, size: size)
        }
        return .system(size: size, weight: weight)
    }

    static func metric(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        if let name = PrivateTypography.firstAvailable(metricCandidates(weight), available: PrivateTypography.activeNames) {
            return Font.custom(name, size: size).monospacedDigit()
        }
        return .system(size: size, weight: weight).width(.condensed).monospacedDigit()
    }

    static func configureUIKitAppearance() {
        let titleFace = PrivateTypography.firstAvailable(bodyCandidates(.semibold), available: PrivateTypography.activeNames)
        let base = titleFace.flatMap { UIFont(name: $0, size: 17) } ?? UIFont.systemFont(ofSize: 17, weight: .semibold)
        let navTitle = UIFontMetrics(forTextStyle: .headline).scaledFont(for: base)
        let navigation = UINavigationBarAppearance()
        navigation.configureWithDefaultBackground()
        navigation.titleTextAttributes = [.font: navTitle, .foregroundColor: UIColor.label,
                                          .kern: headingTracking]
        UINavigationBar.appearance().standardAppearance = navigation
        UINavigationBar.appearance().compactAppearance = navigation
        UINavigationBar.appearance().scrollEdgeAppearance = navigation
        UINavigationBar.appearance().tintColor = UIColor(Color.appAccent)
        UIRefreshControl.appearance().tintColor = .clear
    }
}
