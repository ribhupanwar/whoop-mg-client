import SwiftUI
import UIKit

enum StrapTypography {
    /// Platform fonts are the permitted fallback in the public design guide.
    /// No extracted Proxima Nova or DIN Pro font data is bundled.
    static let headingTracking: CGFloat = 1.0

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    static func metric(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    static func configureUIKitAppearance() {
        let navTitle = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: UIFont.systemFont(ofSize: 17, weight: .semibold))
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
