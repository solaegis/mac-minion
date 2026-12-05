import Foundation

/// A small ZIP writer: deflated entries, names exactly as given (Minion stores absolute paths, with the
/// leading slash), no ZIP64. Enough for settings and SavedVariables backups.
public struct ZipWriter {
    public struct Entry {
        public let name: String
        public let data: Data
        public let modified: Date

        public init(name: String, data: Data, modified: Date) {
            self.name = name; self.data = data; self.modified = modified
        }
    }

    public static func write(_ entries: [Entry], to url: URL) throws {
        var out = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            // Deflate when it helps; store otherwise. NSData's .zlib is raw DEFLATE, as ZIP wants.
            let deflated = (try? (entry.data as NSData).compressed(using: .zlib) as Data) ?? entry.data
            let useDeflate = deflated.count < entry.data.count
            let body = useDeflate ? deflated : entry.data
            let (time, date) = dosDateTime(entry.modified)
            let offset = UInt32(out.count)

            out.append(le32(0x04034b50))
            out.append(le16(20)); out.append(le16(0x0800)) // version, flags: UTF-8 names
            out.append(le16(useDeflate ? 8 : 0)); out.append(le16(time)); out.append(le16(date))
            out.append(le32(crc)); out.append(le32(UInt32(body.count))); out.append(le32(UInt32(entry.data.count)))
            out.append(le16(UInt16(name.count))); out.append(le16(0))
            out.append(name); out.append(body)

            central.append(le32(0x02014b50))
            central.append(le16(20)); central.append(le16(20)); central.append(le16(0x0800))
            central.append(le16(useDeflate ? 8 : 0)); central.append(le16(time)); central.append(le16(date))
            central.append(le32(crc)); central.append(le32(UInt32(body.count))); central.append(le32(UInt32(entry.data.count)))
            central.append(le16(UInt16(name.count))); central.append(le16(0)); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(0)); central.append(le32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.append(le32(0x06054b50)); out.append(le16(0)); out.append(le16(0))
        out.append(le16(UInt16(entries.count))); out.append(le16(UInt16(entries.count)))
        out.append(le32(UInt32(central.count))); out.append(le32(centralOffset)); out.append(le16(0))
        try out.write(to: url, options: .atomic)
    }

    static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(max((c.year ?? 1980) - 1980, 0) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}

/// Reads ZIP archives written by Minion, ZipWriter, or common zip tools (stored or deflated; no ZIP64).
/// Keeps install and restore off `/usr/bin/unzip` and `/usr/bin/ditto` so App Store builds stay sandboxed.
public enum ZipReader {
    /// Soft caps against zip bombs. Addon zips are tiny; whole-game backups can be larger.
    public static let maxEntryBytes = 64 * 1024 * 1024
    public static let maxArchiveBytes = 512 * 1024 * 1024

    public struct Entry: Sendable {
        public let name: String
        public let data: Data
    }

    public static func entries(in zip: URL) throws -> [String] {
        try read(zip).map(\.name).filter { !$0.hasSuffix("/") }
    }

    public static func read(_ zip: URL) throws -> [Entry] {
        let bytes = try Data(contentsOf: zip)
        guard bytes.count >= 22 else { throw ZipError.truncated }
        let eocd = try findEOCD(in: bytes)
        let total = Int(u16(bytes, eocd + 10))
        let centralSize = Int(u32(bytes, eocd + 12))
        let centralOffset = Int(u32(bytes, eocd + 16))
        guard centralOffset >= 0, centralOffset + centralSize <= bytes.count else { throw ZipError.truncated }
        var offset = centralOffset
        var out: [Entry] = []
        out.reserveCapacity(total)
        var totalUncompressed = 0
        for _ in 0..<total {
            guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x02014b50 else { throw ZipError.truncated }
            let method = Int(u16(bytes, offset + 10))
            let crc = u32(bytes, offset + 16)
            let compSize = Int(u32(bytes, offset + 20))
            let uncompSize = Int(u32(bytes, offset + 24))
            let nameLen = Int(u16(bytes, offset + 28))
            let extraLen = Int(u16(bytes, offset + 30))
            let commentLen = Int(u16(bytes, offset + 32))
            let localOffset = Int(u32(bytes, offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLen <= bytes.count else { throw ZipError.truncated }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            offset = nameStart + nameLen + extraLen + commentLen
            if name.hasSuffix("/") { continue }
            guard uncompSize >= 0, uncompSize <= maxEntryBytes else { throw ZipError.inflate }
            totalUncompressed += uncompSize
            guard totalUncompressed <= maxArchiveBytes else { throw ZipError.inflate }
            let data = try payload(in: bytes, localOffset: localOffset, method: method,
                                   compressedSize: compSize, uncompressedSize: uncompSize, crc: crc)
            out.append(Entry(name: name, data: data))
        }
        return out
    }

    /// Resolves an archive entry name under `dest`, rejecting `..` and other escapes (Zip Slip).
    public static func containedFile(dest: URL, entryName: String) throws -> URL {
        let trimmed = entryName.drop(while: { $0 == "/" || $0 == "\\" })
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { throw ZipError.truncated }
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." }) else { throw ZipError.truncated }
        let destRoot = dest.resolvingSymlinksInPath().standardizedFileURL
        let file = destRoot.appending(path: parts.map(String.init).joined(separator: "/")).standardizedFileURL
        let prefix = destRoot.path.hasSuffix("/") ? destRoot.path : destRoot.path + "/"
        guard file.path == destRoot.path || file.path.hasPrefix(prefix) else { throw ZipError.truncated }
        return file
    }

    /// Unpacks every file entry under `dest`, creating intermediate directories. Directory entries are skipped.
    public static func unzip(_ zip: URL, to dest: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let destRoot = dest.resolvingSymlinksInPath().standardizedFileURL
        let prefix = destRoot.path.hasSuffix("/") ? destRoot.path : destRoot.path + "/"
        for entry in try read(zip) {
            let file = try containedFile(dest: destRoot, entryName: entry.name)
            let parent = file.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let parentStd = parent.resolvingSymlinksInPath().standardizedFileURL
            guard parentStd.path == destRoot.path || parentStd.path.hasPrefix(prefix) else { throw ZipError.truncated }
            try entry.data.write(to: file, options: .atomic)
        }
    }

    /// Unpacks one named entry (exact archive name) into `dest` and returns the file URL.
    public static func unzip(_ entryName: String, from zip: URL, to dest: URL) throws -> URL? {
        let want = entryName.drop(while: { $0 == "/" || $0 == "\\" })
        guard let entry = try read(zip).first(where: {
            $0.name.drop(while: { $0 == "/" || $0 == "\\" }) == want
        }) else { return nil }
        let fm = FileManager.default
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let destRoot = dest.resolvingSymlinksInPath().standardizedFileURL
        let prefix = destRoot.path.hasSuffix("/") ? destRoot.path : destRoot.path + "/"
        let file = try containedFile(dest: destRoot, entryName: String(want))
        let parent = file.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let parentStd = parent.resolvingSymlinksInPath().standardizedFileURL
        guard parentStd.path == destRoot.path || parentStd.path.hasPrefix(prefix) else { throw ZipError.truncated }
        try entry.data.write(to: file, options: .atomic)
        return file
    }

    private static func payload(in bytes: Data, localOffset: Int, method: Int,
                                compressedSize: Int, uncompressedSize: Int, crc: UInt32) throws -> Data {
        guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x04034b50 else { throw ZipError.truncated }
        let nameLen = Int(u16(bytes, localOffset + 26))
        let extraLen = Int(u16(bytes, localOffset + 28))
        let dataStart = localOffset + 30 + nameLen + extraLen
        guard compressedSize >= 0, dataStart + compressedSize <= bytes.count else { throw ZipError.truncated }
        let body = bytes[dataStart..<(dataStart + compressedSize)]
        let decoded: Data
        switch method {
        case 0:
            guard body.count == uncompressedSize else { throw ZipError.truncated }
            decoded = Data(body)
        case 8:
            decoded = try inflate(Data(body), expected: uncompressedSize)
        default:
            throw ZipError.unsupported
        }
        guard CRC32.checksum(decoded) == crc else { throw ZipError.truncated }
        return decoded
    }

    private static func inflate(_ data: Data, expected: Int) throws -> Data {
        if expected == 0 { return Data() }
        guard expected > 0, expected <= maxEntryBytes else { throw ZipError.inflate }
        // NSData's .zlib is raw DEFLATE (no zlib wrapper), matching ZipWriter and Info-ZIP method 8.
        guard let decoded = try? (data as NSData).decompressed(using: .zlib) as Data else { throw ZipError.inflate }
        guard decoded.count == expected else { throw ZipError.inflate }
        return decoded
    }

    private static func findEOCD(in bytes: Data) throws -> Int {
        // EOCD is at least 22 bytes; comment can push it earlier. Scan from the end.
        let minEOCD = 22
        let maxComment = 0xFFFF
        let start = max(0, bytes.count - minEOCD - maxComment)
        var i = bytes.count - minEOCD
        while i >= start {
            if u32(bytes, i) == 0x06054b50 { return i }
            i -= 1
        }
        throw ZipError.truncated
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}

public enum ZipError: LocalizedError {
    case truncated, unsupported, inflate

    public var errorDescription: String? {
        switch self {
        case .truncated: String(localized: "The zip file is truncated or damaged.", bundle: .kit)
        case .unsupported: String(localized: "The zip uses a compression method MacMinion can't read.", bundle: .kit)
        case .inflate: String(localized: "The zip couldn't be unpacked.", bundle: .kit)
        }
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFFFFFF
    }
}
