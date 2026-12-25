import Foundation

/// A file or folder in a ZIP file.
public struct ZipEntry: Hashable, Sendable {
    /// Its place, always with forward slashes ("photos/1.jpg") and safe to add to the path of a folder.
    /// The path of a folder ends with a slash.
    public let path: String
    public let size: Int64
    public let compressedSize: Int64
    public let crc: UInt32
    /// nil when the ZIP file has no valid date.
    public let modified: Date?
    public let isFolder: Bool

    /// Its number in the list, where its header is, and how it was packed.
    let index: Int
    let offset: Int64
    let method: UInt16
}

/// Reads ZIP files of this app, and those that people make on a PC when they unpack a project and pack it again.
/// Nothing in the file is trusted. Everything that shows in its list is checked before anything is unpacked:
/// unsafe names, passwords, unknown methods, files that overlap, sizes that cannot be true.
/// A reader can be used from several threads.
public final class ZipReader: Sendable {
    /// In the order of the ZIP file. ZIP files from a Mac can also have a folder `__MACOSX` and files `.DS_Store`,
    /// which are no part of a project.
    public let entries: [ZipEntry]

    private let file: FileParts
    /// For each entry, where the next thing in the ZIP file begins.
    private let ends: [Int64]

    /// Enough for a quarter of a million files. The list is held in memory.
    private static let largestList: Int64 = 32 << 20

    public init(url: URL) throws {
        file = try FileParts(url)
        let list = try ZipReader.findList(file)
        guard list.size <= ZipReader.largestList else { throw ArchiveError.tooManyFiles }
        entries = try ZipReader.readList(try file.bytes(at: list.offset, Int(list.size)), start: list.offset)
        // Without ZIP64 there is only room for the last 16 bits of a large number.
        guard UInt16(truncatingIfNeeded: entries.count) == UInt16(truncatingIfNeeded: list.count) else {
            throw ArchiveError.damaged
        }
        ends = try ZipReader.findEnds(entries, listStart: list.offset)
    }

    /// False for paths that could lead out of the folder they are unpacked to, or that are not clean:
    /// absolute ones, "..", drive letters, control characters, empty parts. A backslash counts as a slash.
    public static func isSafe(path: String) -> Bool { ZipFormat.safePath(path) != nil }

    /// The content of a small file. Throws when it is larger than `limit` or damaged.
    public func data(of entry: ZipEntry, limit: Int = 64 << 20) throws -> Data {
        guard entry.size <= Int64(limit) else { throw ArchiveError.tooLarge(entry.path) }
        var data = Data()
        data.reserveCapacity(Int(entry.size))
        try unpack(entry) { data.append($0.bindMemory(to: UInt8.self)) }
        return data
    }

    /// Unpacks a file of any size to `url`, or makes the folder; folders on the way there are made too.
    /// Replaces nothing: throws when there is already a file. A file that turns out to be damaged is removed again.
    /// `progress` gets the number of bytes written so far and returns false to stop.
    public func extract(_ entry: ZipEntry, to url: URL, progress: ((Int64) -> Bool)? = nil) throws {
        let manager = FileManager.default
        guard !entry.isFolder else {
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            return
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let output = try FileHandle.creating(url)
        do {
            var done: Int64 = 0
            try unpack(entry) { piece in
                try output.write(contentsOf: piece)
                done += Int64(piece.count)
                if let progress, !progress(done) { throw ArchiveError.cancelled }
            }
            try output.close()
        } catch {
            try? output.close()
            try? manager.removeItem(at: url)
            throw error
        }
        if let modified = entry.modified { // not worth an error
            try? manager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    // MARK: One file

    /// Reads, unpacks and checks a file piece by piece.
    private func unpack(_ entry: ZipEntry, to sink: @escaping Inflater.Sink) throws {
        var position = try dataStart(of: entry)
        let end = position + entry.compressedSize
        let file = self.file
        func next(_ most: Int) throws -> Data {
            let piece = try file.piece(at: position, Int(min(Int64(most), end - position)))
            position += Int64(piece.count)
            return piece
        }

        var size: Int64 = 0
        var crc = CRC32()
        func check(_ piece: UnsafeRawBufferPointer) throws {
            size += Int64(piece.count)
            // A file made to fill the phone unpacks to more than it says.
            guard size <= entry.size else { throw ArchiveError.damagedFile(entry.path) }
            crc.update(piece)
            try sink(piece)
        }

        if entry.method == ZipFormat.stored {
            while position < end {
                try inPool {
                    let piece = try next(ZipFormat.pieceSize)
                    guard !piece.isEmpty else { throw ArchiveError.cutOff }
                    try piece.withUnsafeBytes { try check($0) }
                }
            }
        } else {
            do {
                try Inflater.run(is64: entry.method == ZipFormat.deflated64, from: { buffer in
                    try inPool {
                        let piece = try next(buffer.count)
                        piece.withUnsafeBytes { buffer.copyMemory(from: $0) }
                        return piece.count
                    }
                }, to: { piece in
                    try inPool { try check(piece) }
                })
            } catch is Inflater.DataError {
                throw ArchiveError.damagedFile(entry.path)
            }
        }
        guard size == entry.size, crc.value == entry.crc else { throw ArchiveError.damagedFile(entry.path) }
    }

    /// Where the packed data of a file begins. Only the header in front of it tells: it can have other additions than the list.
    private func dataStart(of entry: ZipEntry) throws -> Int64 {
        guard entries.indices.contains(entry.index), entries[entry.index] == entry else {
            throw ArchiveError.notInArchive(entry.path)
        }
        let header = try file.bytes(at: entry.offset, ZipFormat.fileHeaderSize)
        guard readU32(header, 0) == ZipFormat.fileHeader, readU16(header, 8) == entry.method else {
            throw ArchiveError.damagedFile(entry.path)
        }
        let nameStart = entry.offset + Int64(ZipFormat.fileHeaderSize)
        let nameSize = Int(readU16(header, 26)), extraSize = Int(readU16(header, 28))
        let start = nameStart + Int64(nameSize + extraSize)
        guard entry.compressedSize <= ends[entry.index] - start else { throw ArchiveError.overlappingFiles }
        let name = ZipFormat.name(try file.bytes(at: nameStart, nameSize)[...])
        guard ZipFormat.safePath(name) == entry.path else { throw ArchiveError.damagedFile(entry.path) }
        return start
    }

    // MARK: The list of files

    private struct List {
        var offset: Int64
        var size: Int64
        var count: Int64
    }

    /// Finds the list from the end of the file. A comment can follow it.
    private static func findList(_ file: FileParts) throws -> List {
        let longest = ZipFormat.listEnd64LocatorSize + ZipFormat.listEndSize + Int(UInt16.max)
        let tailStart = max(0, file.length - Int64(longest))
        let tail = try file.bytes(at: tailStart, Int(file.length - tailStart))
        guard let end = findListEnd(tail) else {
            let start = try file.bytes(at: 0, Int(min(4, file.length)))
            let isZip = start.count == 4 && readU32(start, 0) == ZipFormat.fileHeader
            throw isZip ? ArchiveError.cutOff : ArchiveError.notAnArchive
        }

        let disk = readU16(tail, end + 4), listDisk = readU16(tail, end + 6)
        let countOnDisk = readU16(tail, end + 8), count = readU16(tail, end + 10)
        guard disk == 0 || disk == ZipFormat.full16, listDisk == 0 || listDisk == ZipFormat.full16, countOnDisk == count else {
            throw ArchiveError.splitArchive
        }
        let size = readU32(tail, end + 12), offset = readU32(tail, end + 16)
        var list = List(offset: Int64(offset), size: Int64(size), count: Int64(count))
        var limit = tailStart + Int64(end)

        let locator = end - ZipFormat.listEnd64LocatorSize
        let is64 = count == ZipFormat.full16 || size == ZipFormat.full32 || offset == ZipFormat.full32
        if is64, locator >= 0, readU32(tail, locator) == ZipFormat.listEnd64Locator {
            let last = tailStart + Int64(locator) - Int64(ZipFormat.listEnd64Size)
            guard let start = Int64(exactly: readU64(tail, locator + 8)), start <= last else { throw ArchiveError.damaged }
            let end64 = try file.bytes(at: start, ZipFormat.listEnd64Size)
            guard readU32(end64, 0) == ZipFormat.listEnd64,
                  let count64 = Int64(exactly: readU64(end64, 32)), let size64 = Int64(exactly: readU64(end64, 40)),
                  let offset64 = Int64(exactly: readU64(end64, 48)) else { throw ArchiveError.damaged }
            if count == ZipFormat.full16 { list.count = count64 }
            if size == ZipFormat.full32 { list.size = size64 }
            if offset == ZipFormat.full32 { list.offset = offset64 }
            limit = start
        }
        guard list.size <= limit, list.offset <= limit - list.size else { throw ArchiveError.damaged }
        return list
    }

    /// Where the closing part begins: best where its comment goes exactly to the end of the file.
    private static func findListEnd(_ tail: [UInt8]) -> Int? {
        var found: Int?
        var i = tail.count - ZipFormat.listEndSize
        while i >= 0 {
            if readU32(tail, i) == ZipFormat.listEnd {
                let rest = tail.count - i - ZipFormat.listEndSize - Int(readU16(tail, i + 20))
                if rest == 0 { return i }
                if rest > 0, found == nil { found = i } // something was added to the ZIP file later
            }
            i -= 1
        }
        return found
    }

    /// `start`: where the list begins in the ZIP file; all files are before it.
    private static func readList(_ list: [UInt8], start: Int64) throws -> [ZipEntry] {
        let calendar = ZipFormat.calendar()
        var entries: [ZipEntry] = []
        var paths: Set<String> = []
        var i = 0
        while i < list.count {
            guard list.count - i >= ZipFormat.listRecordSize, readU32(list, i) == ZipFormat.listRecord else {
                throw ArchiveError.damaged
            }
            let nameStart = i + ZipFormat.listRecordSize
            let extraStart = nameStart + Int(readU16(list, i + 28))
            let commentStart = extraStart + Int(readU16(list, i + 30))
            let next = commentStart + Int(readU16(list, i + 32))
            guard next <= list.count else { throw ArchiveError.damaged }

            let name = ZipFormat.name(list[nameStart..<extraStart])
            guard let path = ZipFormat.safePath(name) else { throw ArchiveError.unsafePath(name) }
            guard paths.insert(path).inserted else { throw ArchiveError.duplicate(path) }
            guard readU16(list, i + 8) & ZipFormat.encryptedFlag == 0 else { throw ArchiveError.encrypted(path) }
            let method = readU16(list, i + 10)
            guard [ZipFormat.stored, ZipFormat.deflated, ZipFormat.deflated64].contains(method) else {
                throw ArchiveError.unsupportedMethod(path, Int(method))
            }

            var size = Int64(readU32(list, i + 24)), compressedSize = Int64(readU32(list, i + 20))
            var offset = Int64(readU32(list, i + 42))
            var modified = DOSDate(day: readU16(list, i + 14), time: readU16(list, i + 12)).date(calendar)
            var j = extraStart
            while j + 4 <= commentStart {
                let id = readU16(list, j), end = j + 4 + Int(readU16(list, j + 2))
                guard end <= commentStart else { break } // some tools fill up with zeros
                j += 4
                if id == ZipFormat.sizes64 {
                    try readLarge(&size, list, &j, end)
                    try readLarge(&compressedSize, list, &j, end)
                    try readLarge(&offset, list, &j, end)
                } else if id == ZipFormat.unixTime, end - j >= 5, list[j] & 1 == 1 {
                    modified = Date(timeIntervalSince1970: Double(Int32(bitPattern: readU32(list, j + 1))))
                }
                j = end
            }

            let last = start - Int64(ZipFormat.fileHeaderSize)
            guard compressedSize <= last, offset <= last - compressedSize, isPossible(size, from: compressedSize, method) else {
                throw ArchiveError.damagedFile(path)
            }
            entries.append(ZipEntry(path: path, size: size, compressedSize: compressedSize, crc: readU32(list, i + 16),
                                    modified: modified, isFolder: ZipFormat.isFolder(path),
                                    index: entries.count, offset: offset, method: method))
            i = next
        }
        return entries
    }

    /// Can this much come from so little? Sizes that were made up would break whatever adds them up.
    private static func isPossible(_ size: Int64, from compressedSize: Int64, _ method: UInt16) -> Bool {
        switch method {
        case ZipFormat.stored: return size == compressedSize
        case ZipFormat.deflated: return size / 1032 <= compressedSize      // at best 258 bytes from 2 bits
        default: return size / 29_128 <= compressedSize                    // Deflate64: 65,538 bytes from 18 bits
        }
    }

    /// Reads a ZIP64 number, which is only there when the field for a short one is full.
    private static func readLarge(_ number: inout Int64, _ list: [UInt8], _ j: inout Int, _ end: Int) throws {
        guard number == Int64(ZipFormat.full32) else { return }
        guard j + 8 <= end, let large = Int64(exactly: readU64(list, j)) else { throw ArchiveError.damaged }
        number = large
        j += 8
    }

    /// Each file has a place of its own. A small ZIP file can only unpack to an enormous size when files share their data.
    private static func findEnds(_ entries: [ZipEntry], listStart: Int64) throws -> [Int64] {
        let order = entries.indices.sorted { entries[$0].offset < entries[$1].offset }
        var ends = [Int64](repeating: listStart, count: entries.count)
        for (i, next) in zip(order, order.dropFirst()) { ends[i] = entries[next].offset }
        for e in entries where e.offset + Int64(ZipFormat.fileHeaderSize) + e.compressedSize > ends[e.index] {
            throw ArchiveError.overlappingFiles
        }
        return ends
    }
}

/// Reads from any place in a file, also from several threads.
private final class FileParts: @unchecked Sendable {
    let length: Int64
    private let file: FileHandle
    private let lock = NSLock() // reading takes two steps: go there, read

    init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        length = Int64(try file.seekToEnd())
    }

    /// At most `count` bytes; none at the end of the file.
    func piece(at offset: Int64, _ count: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try file.seek(toOffset: UInt64(offset))
        return try file.read(upToCount: count) ?? Data()
    }

    /// Exactly `count` bytes.
    func bytes(at offset: Int64, _ count: Int) throws -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(count)
        while bytes.count < count {
            try inPool {
                let next = try piece(at: offset + Int64(bytes.count), min(count - bytes.count, ZipFormat.pieceSize))
                guard !next.isEmpty else { throw ArchiveError.cutOff }
                bytes.append(contentsOf: next)
            }
        }
        return bytes
    }
}
