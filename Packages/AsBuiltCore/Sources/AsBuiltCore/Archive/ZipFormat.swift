import Foundation

/// What writer and reader share of the ZIP format (PKWARE APPNOTE 6.3).
/// A ZIP file is: a header and the content for each file, then the list of all files (the "central directory"), then its end.
enum ZipFormat {
    // Each part starts with one of these numbers.
    static let fileHeader: UInt32 = 0x0403_4B50
    static let listRecord: UInt32 = 0x0201_4B50
    static let listEnd: UInt32 = 0x0605_4B50
    static let listEnd64: UInt32 = 0x0606_4B50
    static let listEnd64Locator: UInt32 = 0x0706_4B50

    // Lengths of the parts, without names and additions.
    static let fileHeaderSize = 30
    static let listRecordSize = 46
    static let listEndSize = 22
    static let listEnd64Size = 56
    static let listEnd64LocatorSize = 20

    // Flags
    static let encryptedFlag: UInt16 = 1
    static let utf8Flag: UInt16 = 1 << 11

    // Methods
    static let stored: UInt16 = 0
    static let deflated: UInt16 = 8
    /// Windows Explorer packs files of more than 2 GB this way.
    static let deflated64: UInt16 = 9

    // Additions to a header ("extra fields")
    static let sizes64: UInt16 = 0x0001
    static let unixTime: UInt16 = 0x5455

    /// These values say that the real number is in a ZIP64 field.
    static let full16: UInt16 = 0xFFFF
    static let full32: UInt32 = 0xFFFF_FFFF

    /// Files are read and written in pieces of this size.
    static let pieceSize = 1 << 20

    private static let slash = UInt8(ascii: "/")

    static func isControl(_ c: UnicodeScalar) -> Bool {
        c.value < 32 || (127...159).contains(c.value)
    }

    static func isFolder(_ path: String) -> Bool { path.utf8.last == slash }

    /// `path` with forward slashes only, or nil when it could lead out of the folder it is unpacked to.
    /// Looks at bytes, as file systems do: for Swift a slash with an accent on it is another character than a slash.
    static func safePath(_ path: String) -> String? {
        let bytes = path.utf8.map { $0 == UInt8(ascii: "\\") ? slash : $0 }
        guard !path.unicodeScalars.contains(where: isControl) else { return nil }
        if bytes.count >= 2, bytes[1] == UInt8(ascii: ":") {
            let letter = bytes[0] | 0x20
            if (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(letter) { return nil }
        }
        var parts = bytes.split(separator: slash, omittingEmptySubsequences: false)
        if parts.count > 1, parts[parts.count - 1].isEmpty { parts.removeLast() } // the slash at the end of a folder
        let dot = UInt8(ascii: ".")
        for part in parts where part.isEmpty || part.elementsEqual([dot]) || part.elementsEqual([dot, dot]) { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Names are UTF-8 today. macOS does not set the flag for it, and older Windows tools use the DOS characters,
    /// so the bytes decide and not the flag.
    static func name(_ bytes: ArraySlice<UInt8>) -> String {
        if let name = String(bytes: bytes, encoding: .utf8) { return name }
        return String(bytes.map { $0 < 128 ? Character(UnicodeScalar($0)) : dosCharacters[Int($0) - 128] })
    }

    /// Characters 128 to 255 of DOS code page 437.
    static let dosCharacters = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐"
            + "└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{A0}"
    )

    /// ZIP dates are local time in the ordinary calendar, whatever calendar the phone shows.
    static func calendar(_ zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}

/// A date as ZIP files store it: local time in steps of two seconds, from 1980 to 2107.
struct DOSDate: Hashable {
    var day: UInt16
    var time: UInt16

    init(day: UInt16, time: UInt16) {
        self.day = day
        self.time = time
    }

    init(_ date: Date, _ calendar: Calendar) {
        let seconds = date.timeIntervalSince1970
        // The calendar cannot take every number; "not a number" fails this test too.
        let isUsable = seconds > 0 && seconds < 5e9
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                        from: isUsable ? date : Date(timeIntervalSince1970: 0))
        let year = c.year ?? 0
        guard year >= 1980 else {
            self.init(day: 0x0021, time: 0) // 1 January 1980
            return
        }
        guard year <= 2107 else {
            self.init(day: 0xFF9F, time: 0xBF7D) // 31 December 2107, 23:59:58
            return
        }
        let day = (year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1)
        let time = (c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2
        self.init(day: UInt16(truncatingIfNeeded: day), time: UInt16(truncatingIfNeeded: time))
    }

    /// nil when there is no valid date; many tools write zeros then.
    func date(_ calendar: Calendar) -> Date? {
        var c = DateComponents()
        c.year = 1980 + Int(day >> 9)
        let month = Int(day >> 5) & 15, dayOfMonth = Int(day) & 31
        let hour = Int(time >> 11), minute = Int(time >> 5) & 63, second = 2 * (Int(time) & 31)
        guard (1...12).contains(month), dayOfMonth > 0, hour < 24, minute < 60, second < 60 else { return nil }
        c.month = month
        c.day = dayOfMonth
        c.hour = hour
        c.minute = minute
        c.second = second
        return calendar.date(from: c)
    }
}

/// The checksum of ZIP files. Eight tables take eight bytes at a time, because a project has gigabytes.
struct CRC32 {
    private var state: UInt32 = 0xFFFF_FFFF

    var value: UInt32 { ~state }

    /// Table k (256 numbers each) moves a byte on past k more bytes.
    private static let tables: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 8 * 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
            t[i] = c
        }
        for i in 256..<(8 * 256) { t[i] = (t[i - 256] >> 8) ^ t[Int(t[i - 256] & 0xFF)] }
        return t
    }()

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        CRC32.tables.withUnsafeBufferPointer { t in
            var crc = state
            var i = 0
            while i + 8 <= bytes.count {
                let word = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt64.self)) ^ UInt64(crc)
                crc = t[1792 + Int(word & 0xFF)]
                crc ^= t[1536 + Int((word >> 8) & 0xFF)]
                crc ^= t[1280 + Int((word >> 16) & 0xFF)]
                crc ^= t[1024 + Int((word >> 24) & 0xFF)]
                crc ^= t[768 + Int((word >> 32) & 0xFF)]
                crc ^= t[512 + Int((word >> 40) & 0xFF)]
                crc ^= t[256 + Int((word >> 48) & 0xFF)]
                crc ^= t[Int(word >> 56)]
                i += 8
            }
            while i < bytes.count {
                crc = t[Int((crc ^ UInt32(bytes[i])) & 0xFF)] ^ (crc >> 8)
                i += 1
            }
            state = crc
        }
    }

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { update($0) }
    }
}

extension FileHandle {
    /// Opens a new empty file; one that is already there stays as it is.
    static func creating(_ url: URL) throws -> FileHandle {
        do {
            try Data().write(to: url, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw ArchiveError.fileExists(url.lastPathComponent)
        }
        do {
            return try FileHandle(forWritingTo: url)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

/// Runs one step of a long copy. Apple's Foundation keeps the data of every read until a pool is emptied:
/// without one, copying a file of 1 GB would take 1 GB of memory.
func inPool<T>(_ step: () throws -> T) throws -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: step)
    #else
    return try step()
    #endif
}
