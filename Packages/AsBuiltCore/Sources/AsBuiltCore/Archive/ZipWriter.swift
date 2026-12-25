import Foundation

/// Writes a ZIP file piece by piece, so that a project of several gigabytes never has to fit in memory.
/// Files are stored, not packed: point clouds hardly shrink, and storing is as fast as copying.
///
/// When a file cannot be added, the ZIP file goes back to where it was before and can still be completed.
/// Use a writer from one thread at a time; only `bytesWritten` may be read from another one.
public final class ZipWriter {
    /// From these values on a number needs a ZIP64 field. Tests use smaller ones, to do without files of 4 GB.
    struct Limits {
        var bytes = Int64(ZipFormat.full32)
        var files = Int(ZipFormat.full16)
    }

    private struct Record {
        let name: [UInt8]
        let size: Int64
        let modified: Date
        let offset: Int64
        var crc: UInt32 = 0
    }

    private let file: FileHandle
    private let limits: Limits
    private let calendar = ZipFormat.calendar()
    /// The list of files, which goes to the end of the ZIP file.
    private var list = ByteWriter()
    private var paths: Set<String> = []
    private var isComplete = false
    private var isBroken = false

    private let lock = NSLock()
    private var written: Int64 = 0

    /// Length of the ZIP file so far, for a progress display.
    public private(set) var bytesWritten: Int64 {
        get {
            lock.lock()
            defer { lock.unlock() }
            return written
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            written = newValue
        }
    }

    /// Starts a new ZIP file. Replaces nothing: throws when there is already a file at `url`.
    public convenience init(url: URL) throws {
        try self.init(url: url, limits: Limits())
    }

    init(url: URL, limits: Limits) throws {
        file = try FileHandle.creating(url)
        self.limits = limits
    }

    /// Adds a copy of a file. `path` is its place in the ZIP file, with forward slashes ("photos/1.jpg").
    /// Without `modified` the date of the file itself is used.
    public func add(file url: URL, as path: String, modified: Date? = nil) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw ArchiveError.notAFile(url.lastPathComponent)
        }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        let size = Int64(try source.seekToEnd())
        try source.seek(toOffset: 0)
        let date = modified ?? attributes[.modificationDate] as? Date ?? Date()
        try add(path, size: size, modified: date) { try source.read(upToCount: $0) }
    }

    /// Adds a file with this content. Without `modified` it gets the present time.
    /// A path that ends with a slash, together with empty data, adds an empty folder.
    public func add(_ data: Data, as path: String, modified: Date? = nil) throws {
        var rest = data
        try add(path, size: Int64(data.count), modified: modified ?? Date()) { count in
            let piece = rest.prefix(count)
            rest = rest.dropFirst(count)
            return piece
        }
    }

    /// `read` gives the next bytes, at most as many as asked for. The size is written before the content,
    /// so content of another size, from a file that something else is writing to, is an error.
    func add(_ path: String, size: Int64, modified: Date, read: (Int) throws -> Data?) throws {
        try checkIsOpen()
        guard let name = ZipFormat.safePath(path), name.utf8.count <= Int(UInt16.max),
              size == 0 || !ZipFormat.isFolder(name) else { throw ArchiveError.unsafePath(path) }
        guard !paths.contains(name) else { throw ArchiveError.duplicate(name) }

        let start = bytesWritten
        var record = Record(name: Array(name.utf8), size: size, modified: modified, offset: start)
        do {
            try write(header(of: record))
            record.crc = try copy(size, of: name, read)
            try file.seek(toOffset: UInt64(start) + 14) // where the header has the checksum
            var crc = ByteWriter()
            crc.u32(record.crc)
            try file.write(contentsOf: crc.bytes)
            try file.seek(toOffset: UInt64(bytesWritten))
        } catch {
            goBack(to: start)
            throw error
        }
        list.append(listRecord(of: record))
        paths.insert(name)
    }

    /// Writes the list of files, without which nothing can open the ZIP file, and closes it.
    public func finish() throws {
        try checkIsOpen()
        let start = bytesWritten
        do {
            try write(list.bytes)
            try write(end(listStart: start, listSize: bytesWritten - start))
            try file.synchronize() // some storage reports only now that it is full
        } catch {
            goBack(to: start)
            throw error
        }
        isComplete = true
        try file.close()
    }

    private func checkIsOpen() throws {
        if isBroken { throw ArchiveError.incomplete }
        if isComplete { throw ArchiveError.alreadyComplete }
    }

    private func write(_ bytes: [UInt8]) throws {
        try file.write(contentsOf: bytes)
        bytesWritten += Int64(bytes.count)
    }

    /// Copies exactly `size` bytes and returns their checksum.
    private func copy(_ size: Int64, of name: String, _ read: (Int) throws -> Data?) throws -> UInt32 {
        var crc = CRC32()
        var left = size
        while left > 0 {
            try inPool {
                let count = Int(min(left, Int64(ZipFormat.pieceSize)))
                guard let piece = try read(count), !piece.isEmpty else { throw ArchiveError.changedWhileCopying(name) }
                crc.update(piece)
                try file.write(contentsOf: piece)
                left -= Int64(piece.count)
                bytesWritten += Int64(piece.count)
            }
        }
        if let more = try read(1), !more.isEmpty { throw ArchiveError.changedWhileCopying(name) }
        return crc.value
    }

    /// Takes back what was written after `start`.
    private func goBack(to start: Int64) {
        do {
            try file.truncate(atOffset: UInt64(start))
            try file.seek(toOffset: UInt64(start))
            bytesWritten = start
        } catch {
            isBroken = true
        }
    }

    // MARK: Format

    private func needs64(_ number: Int64) -> Bool { number >= limits.bytes }

    private func field32(_ number: Int64) -> UInt32 {
        needs64(number) ? ZipFormat.full32 : UInt32(truncatingIfNeeded: number)
    }

    /// What goes before the content of a file.
    private func header(of r: Record) -> [UInt8] {
        let extra = additions(needs64(r.size) ? [r.size, r.size] : [], r.modified)
        var w = ByteWriter()
        w.u32(ZipFormat.fileHeader)
        fields(of: r, is64: needs64(r.size), extraSize: extra.count, &w)
        w.append(r.name)
        w.append(extra)
        return w.bytes
    }

    private func listRecord(of r: Record) -> [UInt8] {
        let numbers = (needs64(r.size) ? [r.size, r.size] : []) + (needs64(r.offset) ? [r.offset] : [])
        let extra = additions(numbers, r.modified)
        var w = ByteWriter()
        w.u32(ZipFormat.listRecord)
        w.u16(20)                                       // made with version 2.0 for DOS: no Unix rights are given
        fields(of: r, is64: !numbers.isEmpty, extraSize: extra.count, &w)
        w.u16(0)                                        // length of the comment
        w.u16(0)                                        // disk
        w.u16(0)                                        // not known to be text
        w.u32(r.name.last == UInt8(ascii: "/") ? 16 : 0) // the DOS mark of a folder
        w.u32(field32(r.offset))
        w.append(r.name)
        w.append(extra)
        return w.bytes
    }

    /// The part that is the same in the header of a file and in the list.
    private func fields(of r: Record, is64: Bool, extraSize: Int, _ w: inout ByteWriter) {
        let date = DOSDate(r.modified, calendar)
        w.u16(is64 ? 45 : 20)                           // version needed: 4.5 for ZIP64
        w.u16(ZipFormat.utf8Flag)
        w.u16(ZipFormat.stored)
        w.u16(date.time)
        w.u16(date.day)
        w.u32(r.crc)
        w.u32(field32(r.size))
        w.u32(field32(r.size))
        w.u16(UInt16(truncatingIfNeeded: r.name.count))
        w.u16(UInt16(truncatingIfNeeded: extraSize))
    }

    /// Large numbers, and the date in UTC: the DOS date does not say in which time zone it was written.
    private func additions(_ numbers: [Int64], _ modified: Date) -> [UInt8] {
        var w = ByteWriter()
        if !numbers.isEmpty {
            w.u16(ZipFormat.sizes64)
            w.u16(UInt16(8 * numbers.count))
            for n in numbers { w.u64(UInt64(n)) }
        }
        if let seconds = Int32(exactly: modified.timeIntervalSince1970.rounded(.down)) {
            w.u16(ZipFormat.unixTime)
            w.u16(5)
            w.u8(1)                                     // only the date of the last change
            w.i32(seconds)
        }
        return w.bytes
    }

    /// What closes a ZIP file: where its list is, twice when a number needs ZIP64.
    private func end(listStart: Int64, listSize: Int64) -> [UInt8] {
        let count = paths.count
        let isMany = count >= limits.files
        var w = ByteWriter()
        if isMany || needs64(listStart) || needs64(listSize) {
            w.u32(ZipFormat.listEnd64)
            w.u64(44)                                   // length of the rest of this part
            w.u16(45)
            w.u16(45)
            w.u32(0)                                    // disk, and the disk with the list
            w.u32(0)
            w.u64(UInt64(count))                        // files on this disk, and on all
            w.u64(UInt64(count))
            w.u64(UInt64(listSize))
            w.u64(UInt64(listStart))
            w.u32(ZipFormat.listEnd64Locator)
            w.u32(0)
            w.u64(UInt64(listStart + listSize))
            w.u32(1)                                    // number of disks
        }
        let shortCount = isMany ? ZipFormat.full16 : UInt16(truncatingIfNeeded: count)
        w.u32(ZipFormat.listEnd)
        w.u16(0)
        w.u16(0)
        w.u16(shortCount)
        w.u16(shortCount)
        w.u32(field32(listSize))
        w.u32(field32(listStart))
        w.u16(0)                                        // length of the comment
        return w.bytes
    }
}
