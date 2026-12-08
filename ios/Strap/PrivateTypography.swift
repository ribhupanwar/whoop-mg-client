import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Owner-supplied licensed faces. No network, bundled commercial files,
/// or font export. Changes apply at launch, not during live tracking.
enum PrivateTypography {
    static let supportedNames: Set<String> = [
        "ProximaNova-Regular", "ProximaNova-Light", "ProximaNova-Medium",
        "ProximaNova-Semibold", "ProximaNova-Bold",
        "DINPro-Regular", "DINPro-Light", "DINPro-Medium", "DINPro-Bold"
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

    /// Resolves an owner-supplied font, repairing Mac name ID 6 in the user's
    /// local sandbox copy only when it reads "OTS-derived-font" and the Windows
    /// SFNT name table already declares a supported PostScript face.
    static func installableFace(from data: Data) -> (name: String, data: Data)? {
        if let direct = supportedPostScriptName(data) {
            return (direct, data)
        }
        guard !data.isEmpty, data.count <= maximumBytes,
              let provider = CGDataProvider(data: data as CFData),
              let font = CGFont(provider),
              (font.postScriptName as String?) == "OTS-derived-font",
              let repaired = repairOTSMacPostScriptName(in: data),
              let verified = supportedPostScriptName(repaired) else {
            return nil
        }
        return (verified, repaired)
    }

    private static func repairOTSMacPostScriptName(in data: Data) -> Data? {
        guard data.count >= 12 else { return nil }
        func u16(_ buf: Data, _ off: Int) -> UInt16 {
            (UInt16(buf[off]) << 8) | UInt16(buf[off + 1])
        }
        func u32(_ buf: Data, _ off: Int) -> UInt32 {
            (UInt32(buf[off]) << 24) | (UInt32(buf[off + 1]) << 16) | (UInt32(buf[off + 2]) << 8) | UInt32(buf[off + 3])
        }
        func putU16(_ buf: inout Data, _ off: Int, _ v: UInt16) {
            buf[off] = UInt8((v >> 8) & 0xFF); buf[off + 1] = UInt8(v & 0xFF)
        }
        func putU32(_ buf: inout Data, _ off: Int, _ v: UInt32) {
            buf[off] = UInt8((v >> 24) & 0xFF); buf[off + 1] = UInt8((v >> 16) & 0xFF)
            buf[off + 2] = UInt8((v >> 8) & 0xFF); buf[off + 3] = UInt8(v & 0xFF)
        }
        func checksum(_ table: Data) -> UInt32 {
            var sum: UInt32 = 0
            var i = 0
            while i < table.count {
                let b0 = UInt32(table[i])
                let b1 = i + 1 < table.count ? UInt32(table[i + 1]) : 0
                let b2 = i + 2 < table.count ? UInt32(table[i + 2]) : 0
                let b3 = i + 3 < table.count ? UInt32(table[i + 3]) : 0
                sum = sum &+ ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
                i += 4
            }
            return sum
        }

        let numTables = Int(u16(data, 4))
        guard numTables > 0, data.count >= 12 + numTables * 16 else { return nil }
        struct TableEntry { let tag: Data; var data: Data }
        var tables: [TableEntry] = []
        var nameIndex: Int?
        var headIndex: Int?
        for i in 0..<numTables {
            let rec = 12 + i * 16
            let tag = data.subdata(in: rec..<(rec + 4))
            let offset = Int(u32(data, rec + 8))
            let length = Int(u32(data, rec + 12))
            guard offset >= 0, length >= 0, offset + length <= data.count else { return nil }
            if tag == Data("name".utf8) { nameIndex = i }
            if tag == Data("head".utf8) { headIndex = i }
            tables.append(TableEntry(tag: tag, data: data.subdata(in: offset..<(offset + length))))
        }
        guard let nIdx = nameIndex else { return nil }
        let nameTbl = tables[nIdx].data
        guard nameTbl.count >= 6 else { return nil }
        let count = Int(u16(nameTbl, 2))
        let storageOffset = Int(u16(nameTbl, 4))
        guard nameTbl.count >= 6 + count * 12, storageOffset <= nameTbl.count else { return nil }

        var winPostScript: String?
        var macPSIndex: Int?
        for i in 0..<count {
            let rec = 6 + i * 12
            let pid = u16(nameTbl, rec)
            let eid = u16(nameTbl, rec + 2)
            let nid = u16(nameTbl, rec + 6)
            let len = Int(u16(nameTbl, rec + 8))
            let off = Int(u16(nameTbl, rec + 10))
            let start = storageOffset + off
            guard nid == 6, start + len <= nameTbl.count else { continue }
            let slice = nameTbl.subdata(in: start..<(start + len))
            if pid == 3 && eid == 1, let s = String(data: slice, encoding: .utf16BigEndian), supportedNames.contains(s) {
                winPostScript = s
            } else if pid == 1 && eid == 0, let s = String(data: slice, encoding: .macOSRoman), s == "OTS-derived-font" {
                macPSIndex = i
            }
        }
        guard let psName = winPostScript, let mIdx = macPSIndex,
              let macBytes = psName.data(using: .macOSRoman) else { return nil }

        var updatedName = nameTbl
        let newOffset = UInt16(nameTbl.count - storageOffset)
        let mRec = 6 + mIdx * 12
        putU16(&updatedName, mRec + 8, UInt16(macBytes.count))
        putU16(&updatedName, mRec + 10, newOffset)
        updatedName.append(macBytes)
        tables[nIdx].data = updatedName

        if let hIdx = headIndex, tables[hIdx].data.count >= 12 {
            putU32(&tables[hIdx].data, 8, 0)
        }
        var out = data.subdata(in: 0..<12)
        let dirSize = tables.count * 16
        out.append(Data(count: dirSize))
        for i in 0..<tables.count {
            let offset = out.count
            let tData = tables[i].data
            out.append(tData)
            let pad = (4 - (tData.count % 4)) % 4
            if pad > 0 { out.append(Data(count: pad)) }
            let rec = 12 + i * 16
            out.replaceSubrange(rec..<(rec + 4), with: tables[i].tag)
            putU32(&out, rec + 4, checksum(tData))
            putU32(&out, rec + 8, UInt32(offset))
            putU32(&out, rec + 12, UInt32(tData.count))
        }
        if let hIdx = headIndex, tables[hIdx].data.count >= 12 {
            let hOffset = Int(u32(out, 12 + hIdx * 16 + 8))
            let adj = UInt32(0xB1B0AFBA) &- checksum(out)
            putU32(&out, hOffset + 8, adj)
        }
        return out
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

    /// Resolve real UIFont identity after process-only registration.
    static let activeNames: Set<String> = {
        var active = Set<String>()
        for name in supportedNames.sorted() {
            for ext in extensions {
                let url = fileURL(name: name, ext: ext)
                guard verifiedName(at: url) == name else { continue }
                var error: Unmanaged<CFError>?
                _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
                if let error { _ = error.takeRetainedValue() }
                if UIFont(name: name, size: 16)?.fontName == name {
                    active.insert(name)
                    break
                }
            }
        }
        return active
    }()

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
                let rawData = try readBounded(url)
                guard let resolved = installableFace(from: rawData) else {
                    result.rejected += 1; continue
                }
                let name = resolved.name
                let data = resolved.data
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
