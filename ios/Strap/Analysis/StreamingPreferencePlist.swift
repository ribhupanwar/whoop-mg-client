import Foundation

/// Writes the `persisted-records.plist` interchange file one top-level entry at
/// a time, so a multi-megabyte preference blob is never duplicated inside a
/// serialized property-list buffer.
///
/// The output is an XML property list whose root is a dictionary. That form is
/// read unchanged by `PropertyListSerialization` (the restore path accepts any
/// format) and by Python `plistlib`, so older restore code and the upgrade
/// verifier remain compatible with archives written before this change.
/// `Data` is emitted as base64 in bounded pieces; other plist values are small
/// and are serialized individually.
final class StreamingPreferencePlistWriter {
    /// A multiple of three so every piece except the last encodes without padding.
    static let pieceBytes = 192 * 1024

    private let handle: FileHandle
    private var carry = Data()
    private var inData = false
    private var closed = false

    init(url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw PersistenceDiagnostics.Failure(message: "Cannot create the preference snapshot.")
        }
        handle = try FileHandle(forWritingTo: url)
        try emit("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
            + "<plist version=\"1.0\">\n<dict>\n")
    }

    deinit { abandon() }

    /// Closes the handle after a failure. The partial file belongs to a private
    /// staging folder that the caller deletes.
    func abandon() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    func finish() throws {
        guard !closed, !inData else { throw PersistenceDiagnostics.Failure(message: "Preference snapshot is incomplete.") }
        try emit("</dict>\n</plist>\n")
        closed = true
        try handle.close()
    }

    // MARK: Data entries (streamed)

    func beginData(key: String) throws {
        guard !closed, !inData else { throw PersistenceDiagnostics.Failure(message: "Preference snapshot is incomplete.") }
        try emit("\t<key>" + Self.escape(key) + "</key>\n\t<data>\n")
        inData = true
        carry.removeAll(keepingCapacity: true)
    }

    /// Accepts pieces of any size; only the unaligned tail (under three bytes)
    /// is retained between calls.
    func append(_ piece: Data) throws {
        guard inData else { throw PersistenceDiagnostics.Failure(message: "Preference data was not started.") }
        guard !piece.isEmpty else { return }
        var offset = piece.startIndex
        if !carry.isEmpty {
            let needed = 3 - carry.count
            let take = min(needed, piece.endIndex - offset)
            carry.append(piece[offset..<(offset + take)])
            offset += take
            if carry.count == 3 {
                try emit(carry.base64EncodedString())
                carry.removeAll(keepingCapacity: true)
            }
        }
        let remaining = piece.endIndex - offset
        let aligned = remaining - remaining % 3
        var cursor = offset
        let end = offset + aligned
        while cursor < end {
            let next = min(cursor + Self.pieceBytes, end)
            try emit(piece[cursor..<next].base64EncodedString())
            cursor = next
        }
        if offset + aligned < piece.endIndex { carry.append(piece[(offset + aligned)...]) }
    }

    func endData() throws {
        guard inData else { throw PersistenceDiagnostics.Failure(message: "Preference data was not started.") }
        if !carry.isEmpty { try emit(carry.base64EncodedString()) }
        carry.removeAll(keepingCapacity: true)
        try emit("\n\t</data>\n")
        inData = false
    }

    // MARK: Other entries

    /// `Data` values stream in bounded slices; anything else is a small scalar
    /// or collection serialized on its own.
    func write(key: String, value: Any) throws {
        if let data = value as? Data {
            try beginData(key: key)
            var offset = data.startIndex
            while offset < data.endIndex {
                let next = min(offset + Self.pieceBytes, data.endIndex)
                try append(data[offset..<next])
                offset = next
            }
            try endData()
            return
        }
        guard PropertyListSerialization.propertyList(value, isValidFor: .xml) else {
            throw PersistenceDiagnostics.Failure(message: "Unsupported preference value type.")
        }
        let xml = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        guard let text = String(data: xml, encoding: .utf8),
              let open = text.range(of: "<plist version=\"1.0\">"),
              let close = text.range(of: "</plist>", options: .backwards), open.upperBound <= close.lowerBound else {
            throw PersistenceDiagnostics.Failure(message: "Cannot encode preference value.")
        }
        let fragment = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        try emit("\t<key>" + Self.escape(key) + "</key>\n\t" + fragment + "\n")
    }

    private func emit(_ text: String) throws { try handle.write(contentsOf: Data(text.utf8)) }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
