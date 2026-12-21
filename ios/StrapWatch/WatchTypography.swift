import CoreText
import SwiftUI

/// Use the owner-licensed STRAP faces in the separate Watch process.
/// Never report a face as available when Core Text silently substituted it.
enum WatchTypography {
    static let requiredFaces: Set<String> = [
        "ProximaNova-Regular", "ProximaNova-Bold", "DINPro-Bold"
    ]
    static let activeFaces: Set<String> = {
        guard let directory = Bundle.main.url(forResource: "PrivateFontResources", withExtension: nil) else {
            return []
        }
        return Set(requiredFaces.filter { name in
            let url = directory.appendingPathComponent(name).appendingPathExtension("ttf")
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            let font = CTFontCreateWithName(name as CFString, 16, nil)
            return CTFontCopyPostScriptName(font) as String == name
        })
    }()

    static func body(_ size: CGFloat = 14, bold: Bool = false,
                     relativeTo style: Font.TextStyle = .body) -> Font {
        let name = bold ? "ProximaNova-Bold" : "ProximaNova-Regular"
        if activeFaces.contains(name) {
            return .custom(name, size: size, relativeTo: style)
        }
        return .system(style, design: .default).weight(bold ? .bold : .regular)
    }

    static func metric(_ prominent: Bool = false) -> Font {
        if activeFaces.contains("DINPro-Bold") {
            return Font.custom("DINPro-Bold", size: prominent ? 40 : 27,
                               relativeTo: prominent ? .largeTitle : .title2).monospacedDigit()
        }
        return Font.system(prominent ? .largeTitle : .title2, design: .default)
            .weight(.bold).monospacedDigit()
    }

    static let caption = body(12, relativeTo: .caption)
    static let captionStrong = body(12, bold: true, relativeTo: .caption)
    static let heading = body(20, bold: true, relativeTo: .title3)
}
