import Foundation

/// Reads `persisted-records.plist` without parsing the whole file into memory.
///
/// Both interchange forms stay supported: the XML list written since Batch 2
/// (and by Python `plistlib`) is parsed with an event-driven `XMLParser`, and the
/// binary `bplist00` list written by earlier app versions is read with
/// positioned reads of its offset table and objects. In either form the root
/// must be a dictionary. A top-level `Data` value is delivered to the visitor in
/// bounded pieces; any other value is small and delivered decoded. Memory is
/// therefore bounded by the largest non-`Data` value, not by the file.
enum PreferencePlistReader {
    struct Visitor {
        var begin: (String) throws -> Void = { _ in }
        var chunk: (Data) throws -> Void = { _ in }
        var end: (String) throws -> Void = { _ in }
        var value: (String, Any) throws -> Void = { _, _ in }
    }

    /// Largest decoded non-top-level-`Data` value accepted.
    static let maximumInlineValueBytes = 16 * 1024 * 1024
    static let maximumDepth = 24
    static let pieceBytes = 256 * 1024

    private static func fail(_ message: String = "Backup preference snapshot is malformed.") -> PersistenceDiagnostics.Failure {
        .init(message: message)
    }

    static func visit(_ url: URL, isAllowed: @escaping (String) -> Bool, _ visitor: Visitor) throws {
        let handle = try FileHandle(forReadingFrom: url)
        let header = try handle.read(upToCount: 8) ?? Data()
        try handle.close()
        var seen = Set<String>()
        var guarded = visitor
        let original = visitor
        guarded.begin = { key in
            guard isAllowed(key) else { throw fail("Backup contains unsupported settings.") }
            guard seen.insert(key).inserted else { throw fail("Backup preference snapshot has a duplicate key.") }
            try original.begin(key)
        }
        guarded.value = { key, value in
            guard isAllowed(key) else { throw fail("Backup contains unsupported settings.") }
            guard seen.insert(key).inserted else { throw fail("Backup preference snapshot has a duplicate key.") }
            try original.value(key, value)
        }
        if header == Data("bplist00".utf8) {
            try BinaryReader(url: url, visitor: guarded).run()
        } else {
            try XMLReader.run(url: url, visitor: guarded)
        }
    }

    // MARK: XML

    private final class XMLReader: NSObject, XMLParserDelegate {
        struct Frame {
            var isDict: Bool
            var key: String?
            var dict: [String: Any] = [:]
            var array: [Any] = []
        }
        let visitor: Visitor
        var stack: [Frame] = []
        var elements: [String] = []
        var rootStarted = false
        var rootFinished = false
        var rootKey: String?
        var text = ""
        var textBytes = 0
        var streamingRootData = false
        var nestedData: Data?
        var base64: [UInt8] = []
        var failure: Error?

        init(visitor: Visitor) { self.visitor = visitor }

        static func run(url: URL, visitor: Visitor) throws {
            guard let stream = InputStream(url: url) else { throw PreferencePlistReader.fail() }
            let parser = XMLParser(stream: stream)
            parser.shouldResolveExternalEntities = false
            let reader = XMLReader(visitor: visitor)
            parser.delegate = reader
            let ok = parser.parse()
            if let error = reader.failure { throw error }
            guard ok, reader.rootFinished else { throw PreferencePlistReader.fail() }
        }

        private func abort(_ error: Error, _ parser: XMLParser) {
            if failure == nil { failure = error }
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            if failure != nil { return }
            elements.append(name)
            guard elements.count <= PreferencePlistReader.maximumDepth else {
                return abort(PreferencePlistReader.fail(), parser)
            }
            do {
                switch name {
                case "plist": break
                case "dict":
                    if !rootStarted { rootStarted = true; if elements != ["plist", "dict"] { throw PreferencePlistReader.fail() } }
                    else { guard !rootFinished else { throw PreferencePlistReader.fail() }
                           stack.append(Frame(isDict: true)) }
                case "array": stack.append(Frame(isDict: false))
                case "data":
                    guard rootStarted else { throw PreferencePlistReader.fail() }
                    base64.removeAll(keepingCapacity: true)
                    if stack.isEmpty {
                        guard let key = rootKey else { throw PreferencePlistReader.fail() }
                        streamingRootData = true
                        try visitor.begin(key)
                    } else { nestedData = Data() }
                default:
                    text = ""; textBytes = 0
                }
            } catch { abort(error, parser) }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if failure != nil { return }
            let inData = elements.last == "data"
            if inData {
                do { try feed(string) } catch { abort(error, parser) }
            } else {
                textBytes += string.utf8.count
                guard textBytes <= PreferencePlistReader.maximumInlineValueBytes else {
                    return abort(PreferencePlistReader.fail("Backup preference value is too large."), parser)
                }
                text += string
            }
        }

        private static let alphabet: Set<UInt8> = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".utf8))

        private func feed(_ string: String) throws {
            for byte in string.utf8 {
                if byte == 32 || byte == 9 || byte == 10 || byte == 13 { continue }
                guard XMLReader.alphabet.contains(byte) else { throw PreferencePlistReader.fail() }
                base64.append(byte)
            }
            let usable = base64.count - base64.count % 4
            guard usable > 0 else { return }
            // Padding may only appear in the final group.
            guard let decoded = Data(base64Encoded: Data(base64[0..<usable])) else { throw PreferencePlistReader.fail() }
            base64.removeFirst(usable)
            try emit(decoded)
        }

        private func emit(_ data: Data) throws {
            if streamingRootData { try visitor.chunk(data) }
            else {
                guard (nestedData?.count ?? 0) + data.count <= PreferencePlistReader.maximumInlineValueBytes else {
                    throw PreferencePlistReader.fail("Backup preference value is too large.")
                }
                nestedData?.append(data)
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { if !elements.isEmpty { elements.removeLast() } }
            if failure != nil { return }
            do {
                switch name {
                case "plist": break
                case "key":
                    if stack.isEmpty { rootKey = text } else { stack[stack.count - 1].key = text }
                case "data":
                    if !base64.isEmpty {
                        guard let tail = Data(base64Encoded: Data(base64)) else { throw PreferencePlistReader.fail() }
                        try emit(tail)
                    }
                    base64.removeAll(keepingCapacity: true)
                    if streamingRootData {
                        streamingRootData = false
                        try visitor.end(rootKey ?? "")
                    } else {
                        try deliver(nestedData ?? Data())
                        nestedData = nil
                    }
                case "string": try deliver(text)
                case "integer":
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let value = Int(trimmed) else { throw PreferencePlistReader.fail() }
                    try deliver(value)
                case "real":
                    guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw PreferencePlistReader.fail() }
                    try deliver(value)
                case "true": try deliver(true)
                case "false": try deliver(false)
                case "date":
                    let formatter = ISO8601DateFormatter()
                    guard let date = formatter.date(from: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw PreferencePlistReader.fail() }
                    try deliver(date)
                case "array":
                    guard let frame = stack.popLast(), !frame.isDict else { throw PreferencePlistReader.fail() }
                    try deliver(frame.array)
                case "dict":
                    if stack.isEmpty { rootFinished = true }
                    else {
                        guard let frame = stack.popLast(), frame.isDict else { throw PreferencePlistReader.fail() }
                        try deliver(frame.dict)
                    }
                default: throw PreferencePlistReader.fail()
                }
            } catch { abort(error, parser) }
        }

        private func deliver(_ value: Any) throws {
            if stack.isEmpty {
                guard let key = rootKey else { throw PreferencePlistReader.fail() }
                rootKey = nil
                try visitor.value(key, value)
            } else if stack[stack.count - 1].isDict {
                guard let key = stack[stack.count - 1].key else { throw PreferencePlistReader.fail() }
                stack[stack.count - 1].dict[key] = value
                stack[stack.count - 1].key = nil
            } else {
                stack[stack.count - 1].array.append(value)
            }
        }
    }

    // MARK: Binary

    private final class BinaryReader {
        let handle: FileHandle
        let visitor: Visitor
        let size: UInt64
        var offsetSize = 0, refSize = 0, objectCount = 0, rootIndex = 0
        var offsets: [UInt64] = []

        init(url: URL, visitor: Visitor) throws {
            let opened = try FileHandle(forReadingFrom: url)
            handle = opened
            self.visitor = visitor
            size = try opened.seekToEnd()
        }
        deinit { try? handle.close() }

        private func bytes(at offset: UInt64, count: Int) throws -> Data {
            guard count >= 0, offset <= size, UInt64(count) <= size - offset else { throw PreferencePlistReader.fail() }
            if count == 0 { return Data() }
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { throw PreferencePlistReader.fail() }
            return data
        }

        private func integer(_ data: Data) -> UInt64 { data.reduce(0) { ($0 << 8) | UInt64($1) } }

        func run() throws {
            guard size >= 40 else { throw PreferencePlistReader.fail() }
            let trailer = try bytes(at: size - 32, count: 32)
            offsetSize = Int(trailer[trailer.startIndex + 6])
            refSize = Int(trailer[trailer.startIndex + 7])
            let objects = integer(trailer.subdata(in: (trailer.startIndex + 8)..<(trailer.startIndex + 16)))
            let root = integer(trailer.subdata(in: (trailer.startIndex + 16)..<(trailer.startIndex + 24)))
            let tableOffset = integer(trailer.subdata(in: (trailer.startIndex + 24)..<(trailer.startIndex + 32)))
            guard (1...8).contains(offsetSize), (1...8).contains(refSize), objects > 0, objects < 50_000_000,
                  root < objects, tableOffset >= 8, tableOffset < size - 32 else { throw PreferencePlistReader.fail() }
            objectCount = Int(objects); rootIndex = Int(root)
            let tableBytes = objects * UInt64(offsetSize)
            guard tableBytes <= 512 * 1024 * 1024, tableOffset + tableBytes <= size - 32 else { throw PreferencePlistReader.fail() }
            let table = try bytes(at: tableOffset, count: Int(tableBytes))
            offsets = (0..<objectCount).map { index in
                let start = table.startIndex + index * offsetSize
                return integer(table.subdata(in: start..<(start + offsetSize)))
            }
            guard offsets.allSatisfy({ $0 >= 8 && $0 < tableOffset }) else { throw PreferencePlistReader.fail() }
            let (marker, count, header) = try head(rootIndex)
            guard marker == 0xD else { throw PreferencePlistReader.fail() }
            let refs = try bytes(at: offsets[rootIndex] + UInt64(header), count: count * refSize * 2)
            func ref(_ n: Int) -> Int {
                let start = refs.startIndex + n * refSize
                return Int(integer(refs.subdata(in: start..<(start + refSize))))
            }
            for i in 0..<count {
                let keyIndex = ref(i), valueIndex = ref(count + i)
                guard keyIndex < objectCount, valueIndex < objectCount,
                      let key = try decode(keyIndex, depth: 1) as? String else { throw PreferencePlistReader.fail() }
                let (valueMarker, length, valueHeader) = try head(valueIndex)
                if valueMarker == 0x4 {
                    try visitor.begin(key)
                    var offset = offsets[valueIndex] + UInt64(valueHeader)
                    var remaining = length
                    while remaining > 0 {
                        let n = min(remaining, PreferencePlistReader.pieceBytes)
                        try visitor.chunk(try bytes(at: offset, count: n))
                        offset += UInt64(n); remaining -= n
                    }
                    try visitor.end(key)
                } else {
                    try visitor.value(key, try decode(valueIndex, depth: 1))
                }
            }
        }

        /// Marker nibble, element count (or byte length) and header size.
        private func head(_ index: Int) throws -> (UInt8, Int, Int) {
            let offset = offsets[index]
            let first = try bytes(at: offset, count: 1)[0]
            let marker = first >> 4, low = Int(first & 0x0F)
            guard [0x0, 0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0xA, 0xD].contains(marker) else { throw PreferencePlistReader.fail() }
            if [0x4, 0x5, 0x6, 0xA, 0xD].contains(marker) {
                if low != 0xF { return (marker, low, 1) }
                let sizeMarker = try bytes(at: offset + 1, count: 1)[0]
                guard sizeMarker >> 4 == 0x1 else { throw PreferencePlistReader.fail() }
                let width = 1 << Int(sizeMarker & 0x0F)
                guard width <= 8 else { throw PreferencePlistReader.fail() }
                let value = integer(try bytes(at: offset + 2, count: width))
                guard value <= UInt64(Int32.max) else { throw PreferencePlistReader.fail() }
                return (marker, Int(value), 2 + width)
            }
            return (marker, low, 1)
        }

        private func decode(_ index: Int, depth: Int) throws -> Any {
            guard depth <= PreferencePlistReader.maximumDepth, index < objectCount else { throw PreferencePlistReader.fail() }
            let offset = offsets[index]
            let first = try bytes(at: offset, count: 1)[0]
            switch first {
            case 0x08: return false
            case 0x09: return true
            case 0x22:
                let raw = UInt32(integer(try bytes(at: offset + 1, count: 4)))
                return Double(Float(bitPattern: raw))
            case 0x23:
                return Double(bitPattern: integer(try bytes(at: offset + 1, count: 8)))
            case 0x33:
                return Date(timeIntervalSinceReferenceDate: Double(bitPattern: integer(try bytes(at: offset + 1, count: 8))))
            default: break
            }
            let (marker, count, header) = try head(index)
            let body = offset + UInt64(header)
            switch marker {
            case 0x1:
                let width = 1 << count
                guard width <= 8 else { throw PreferencePlistReader.fail() }
                let raw = integer(try bytes(at: offset + 1, count: width))
                return width == 8 ? Int(Int64(bitPattern: raw)) : Int(raw)
            case 0x4:
                guard count <= PreferencePlistReader.maximumInlineValueBytes else { throw PreferencePlistReader.fail("Backup preference value is too large.") }
                return try bytes(at: body, count: count)
            case 0x5:
                guard count <= PreferencePlistReader.maximumInlineValueBytes else { throw PreferencePlistReader.fail("Backup preference value is too large.") }
                guard let s = String(data: try bytes(at: body, count: count), encoding: .ascii) else { throw PreferencePlistReader.fail() }
                return s
            case 0x6:
                guard count <= PreferencePlistReader.maximumInlineValueBytes / 2 else { throw PreferencePlistReader.fail("Backup preference value is too large.") }
                guard let s = String(data: try bytes(at: body, count: count * 2), encoding: .utf16BigEndian) else { throw PreferencePlistReader.fail() }
                return s
            case 0xA:
                guard count <= 1_000_000 else { throw PreferencePlistReader.fail() }
                let refs = try bytes(at: body, count: count * refSize)
                return try (0..<count).map { n -> Any in
                    let start = refs.startIndex + n * refSize
                    return try decode(Int(integer(refs.subdata(in: start..<(start + refSize)))), depth: depth + 1)
                }
            case 0xD:
                guard count <= 1_000_000 else { throw PreferencePlistReader.fail() }
                let refs = try bytes(at: body, count: count * refSize * 2)
                var result: [String: Any] = [:]
                for n in 0..<count {
                    let k = refs.startIndex + n * refSize, v = refs.startIndex + (count + n) * refSize
                    guard let key = try decode(Int(integer(refs.subdata(in: k..<(k + refSize)))), depth: depth + 1) as? String else {
                        throw PreferencePlistReader.fail()
                    }
                    result[key] = try decode(Int(integer(refs.subdata(in: v..<(v + refSize)))), depth: depth + 1)
                }
                return result
            default: throw PreferencePlistReader.fail()
            }
        }
    }
}
