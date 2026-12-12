import Foundation

enum BuildInfo {
    static var revision: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "StrapBuildRevision") as? String,
              value.count >= 7, value.allSatisfy({ $0.isHexDigit }) else { return "local" }
        return String(value.prefix(7))
    }

    /// Marketing app version. Used as diagnostics evidence only; never part of
    /// the paired-band identity hash, so the hash is stable across upgrades.
    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }
}
