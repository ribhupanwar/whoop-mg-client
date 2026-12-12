import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Owner-supplied licensed faces from the app bundle or local imports.
/// Changes apply at launch, outside live tracking.
enum PrivateTypography {
    static let supportedNames: Set<String> = [
        "ProximaNova-Regular", "ProximaNova-Light", "ProximaNova-Medium",
        "ProximaNova-Semibold", "ProximaNova-Bold",
        "ProximaNova-LightIt", "ProximaNova-RegularIt", "ProximaNova-BoldIt",
        "DINPro-Regular", "DINPro-Light", "DINPro-Bold"
    ]
    private static let extensions = ["ttf", "otf"]
    private static let maximumBytes = 4 * 1024 * 1024
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrivateTypography", isDirectory: true)
    }

    struct ImportResult {
        var installed: [String] = []
        var rejected = 0
    }
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func supportedPostScriptName(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= maximumBytes,
              let provider = CGDataProvider(data: data as CFData),
              let font = CGFont(provider),
              let ps = font.postScriptName else { return nil }
        let name = ps as String
        // Never accept an ambiguous OTS-derived-font by its file name.
        return supportedNames.contains(name) ? name : nil
    }

    private static func fileURL(name: String, ext: String) -> URL {
        directory.appendingPathComponent(name).appendingPathExtension(ext)
    }

    private static func readBounded(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var result = Data()
        while result.count <= maximumBytes {
            let remaining = maximumBytes + 1 - result.count
            let chunk = try file.read(upToCount: min(65_536, remaining)) ?? Data()
            if chunk.isEmpty { break }
            result.append(chunk)
        }
        guard !result.isEmpty, result.count <= maximumBytes else {
            throw Failure(message: "Empty or oversized font file.")
        }
        return result
    }

    private static func verifiedName(at url: URL) -> String? {
        guard let data = try? readBounded(url) else { return nil }
        return supportedPostScriptName(data)
    }

    enum Source: String {
        case imported = "Imported"
        case bundled = "App bundle"
    }

    static let bundledDirectory = Bundle.main.url(forResource: "PrivateFontResources", withExtension: nil)

    /// Report a face as active only when registration and both resolution paths succeed.
    static let activeSources: [String: Source] = {
        var active: [String: Source] = [:]
        for name in supportedNames.sorted() {
            if let folder = bundledDirectory {
                let url = folder.appendingPathComponent(name).appendingPathExtension("ttf")
                if register(name, at: url) {
                    active[name] = .bundled
                    continue
                }
            }
            for ext in extensions {
                if register(name, at: fileURL(name: name, ext: ext)) {
                    active[name] = .imported
                    break
                }
            }
        }
        return active
    }()

    static let activeNames = Set(activeSources.keys)

    private static func register(_ name: String, at url: URL) -> Bool {
        guard verifiedName(at: url) == name,
              CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) else { return false }
        return resolvesInCoreTextAndUIKit(name)
    }

    static func resolvesInCoreTextAndUIKit(_ name: String) -> Bool {
        let font = CTFontCreateWithName(name as CFString, 16, nil)
        return CTFontCopyPostScriptName(font) as String == name && UIFont(name: name, size: 16)?.fontName == name
    }

    static func pendingNames() -> [String] {
        supportedNames.sorted().filter { name in
            extensions.contains { verifiedName(at: fileURL(name: name, ext: $0)) == name }
        }
    }

    static func install(_ urls: [URL]) throws -> ImportResult {
        guard !urls.isEmpty, urls.count <= 16 else {
            throw Failure(message: "Select up to 16 individual TTF or OTF files.")
        }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        var result = ImportResult()
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            do {
                guard extensions.contains(ext) else {
                    result.rejected += 1; continue
                }
                let data = try readBounded(url)
                guard let name = supportedPostScriptName(data) else {
                    result.rejected += 1; continue
                }
                // Preserve the originally validated bytes in the app sandbox.
                try data.write(to: fileURL(name: name, ext: ext),
                               options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                for other in extensions where other != ext {
                    let previous = fileURL(name: name, ext: other)
                    if FileManager.default.fileExists(atPath: previous.path) {
                        try FileManager.default.removeItem(at: previous)
                    }
                }
                if !result.installed.contains(name) { result.installed.append(name) }
            } catch {
                result.rejected += 1
            }
        }
        result.installed.sort()
        return result
    }

    static func removeInstalled() throws {
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    static func firstAvailable(_ candidates: [String], available: Set<String>) -> String? {
        candidates.first { available.contains($0) }
    }
}
