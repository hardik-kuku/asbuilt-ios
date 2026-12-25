import Foundation
import AsBuiltCore

/// A complete copy of a project, and the way back.
///
/// The backup is the project folder with a list of its files (`backup.json`: size and checksum of each). Restoring
/// always makes a new project. It never writes into one that is already on the iPhone.
enum ProjectBackup {
    static let listName = "backup.json"

    struct Entry: Codable, Equatable {
        var bytes: Int
        var sum: String
    }

    struct List: Codable {
        var made: Date
        var files: [String: Entry]
    }

    struct Restored {
        var record: ProjectRecord
        /// False for a folder without a list: it was copied, but nobody can say whether something was missing before.
        var isComplete: Bool
    }

    struct Problem: LocalizedError, Equatable {
        let text: String
        var errorDescription: String? { text }
    }

    // MARK: Backup

    /// Packs the project into a new ZIP file in the temporary folder and reads it back. The project is only read.
    static func pack(_ project: URL, name: String, free: Int?) throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("backup", isDirectory: true)
        try? fm.removeItem(at: folder) // an older backup that was shared already
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let out = folder.appendingPathComponent("\(FileNames.safe(name)) backup \(FileNames.stamp()).zip")
        do {
            try pack(project, to: out, free: free)
            return out
        } catch {
            try? fm.removeItem(at: out)
            throw error
        }
    }

    static func pack(_ project: URL, to out: URL, free: Int?) throws {
        let all = try files(in: project).filter { $0.path != listName }
        try checkSpace(all.reduce(0) { $0 + $1.bytes }, free: free)
        let before = try list(of: project), top = project.lastPathComponent
        let zip = try ZipWriter(url: out)
        for f in all { try pool { try zip.add(file: f.url, as: "\(top)/\(f.path)") } }
        try zip.add(JSONIO.encoder().encode(List(made: Date(), files: before)), as: "\(top)/\(listName)")
        try zip.finish()
        guard try list(of: project) == before else { throw Problem(text: "The project changed while the backup was made. Close all scans and try again.") }
        let back = try ZipReader(url: out)
        guard back.entries.count == all.count + 1 else { throw Problem(text: "The backup is not complete. Try again.") }
    }

    // MARK: Restore

    /// Adds a backup to `root` as a new project: the ZIP file, or the folder that was unpacked from it.
    static func restore(from picked: URL, into root: URL, names: Set<String>, free: Int?) throws -> Restored {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: picked.path, isDirectory: &isFolder) else { throw Problem(text: "The backup cannot be opened.") }
        guard !isFolder.boolValue else { return try restore(folder: picked, into: root, names: names, free: free) }
        let zip = try ZipReader(url: picked)
        let parts = zip.entries.filter { !$0.path.hasPrefix("__MACOSX/") && !$0.path.hasSuffix(".DS_Store") }
        // Before anything is written: a ZIP file says how large its files are, and unpacking stops at that size.
        // Added in floating point, because a damaged file can claim any size.
        try checkSpace(Int(min(parts.reduce(0.0) { $0 + Double($1.size) }, 1e15)), free: free)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("unpack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for part in parts { try pool { try zip.extract(part, to: work.appendingPathComponent(part.path)) } }
        // The unpacked files are ours, so they are moved and not copied again.
        return try restore(folder: work, into: root, names: names, free: nil, move: true)
    }

    private static func restore(folder picked: URL, into root: URL, names: Set<String>, free: Int?, move: Bool = false) throws -> Restored {
        let fm = FileManager.default
        let source = try projectFolder(in: picked)
        guard var record = JSONIO.read(ProjectRecord.self, from: source.appendingPathComponent("project.json")) else {
            throw Problem(text: "This folder is not an AsBuilt project, or its project file is damaged.")
        }
        let found = try files(in: source)
        try checkSpace(found.reduce(0) { $0 + $1.bytes }, free: free)
        let work = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        if move { try fm.moveItem(at: source, to: work) } else { try fm.copyItem(at: source, to: work) }

        let known = JSONIO.read(List.self, from: work.appendingPathComponent(listName))
        if known == nil, fm.fileExists(atPath: work.appendingPathComponent(listName).path) {
            throw Problem(text: "The list of files in this backup is damaged, so it cannot be checked. Nothing was added.")
        }
        let copied = try list(of: work)
        if let known {
            let wrong = known.files.filter { copied[$0.key] != $0.value }.keys.sorted()
            guard wrong.isEmpty else {
                throw Problem(text: "\(wrong.count) \(wrong.count == 1 ? "file" : "files") of this backup are missing or damaged, for example \(wrong[0]). Nothing was added.")
            }
        } else if !move {
            guard try list(of: source) == copied else { throw Problem(text: "The folder changed while it was copied. Try again.") }
        }
        try? fm.removeItem(at: work.appendingPathComponent(listName))

        record.id = UUID()
        record.name = freeName(record.name, names)
        record.folderName = "\(FileNames.safe(record.name))_\(record.id.uuidString)"
        try JSONIO.write(record, to: work.appendingPathComponent("project.json"))
        try fm.createDirectory(at: work.appendingPathComponent("Scans", isDirectory: true), withIntermediateDirectories: true)
        // One step: a project is either there completely or not at all.
        try fm.moveItem(at: work, to: root.appendingPathComponent(record.folderName, isDirectory: true))
        return Restored(record: record, isComplete: known != nil)
    }

    /// The picked folder, or the only folder in it: unpacking can add one around the project.
    private static func projectFolder(in picked: URL) throws -> URL {
        let fm = FileManager.default
        func isProject(_ u: URL) -> Bool { fm.fileExists(atPath: u.appendingPathComponent("project.json").path) }
        if isProject(picked) { return picked }
        let inside = ((try? fm.contentsOfDirectory(at: picked, includingPropertiesForKeys: nil)) ?? []).filter(isProject)
        guard inside.count == 1 else {
            throw Problem(text: inside.isEmpty ? "There is no AsBuilt project in this folder." : "There is more than one project in this folder. Choose one of them.")
        }
        return inside[0]
    }

    static func freeName(_ name: String, _ taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let first = "\(name) (restored)"
        guard taken.contains(first) else { return first }
        var n = 2
        while taken.contains("\(name) (restored \(n))") { n += 1 }
        return "\(name) (restored \(n))"
    }

    // MARK: Files

    /// All files below a folder, with paths written with "/". A link is refused: it could point outside the project.
    static func files(in dir: URL) throws -> [(path: String, url: URL, bytes: Int)] {
        let fm = FileManager.default
        var out: [(path: String, url: URL, bytes: Int)] = []
        func walk(_ folder: URL, _ prefix: String) throws {
            for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where name != ".DS_Store" {
                let url = folder.appendingPathComponent(name)
                let attributes = try fm.attributesOfItem(atPath: url.path)
                switch attributes[.type] as? FileAttributeType {
                case .typeDirectory?: try walk(url, prefix + name + "/")
                case .typeRegular?: out.append((path: prefix + name, url: url, bytes: (attributes[.size] as? NSNumber)?.intValue ?? 0))
                default: throw Problem(text: "\(prefix + name) is not a normal file, so this folder cannot be used.")
                }
            }
        }
        try walk(dir, "")
        return out
    }

    static func list(of dir: URL) throws -> [String: Entry] {
        var out: [String: Entry] = [:]
        for f in try files(in: dir) where f.path != listName { out[f.path] = Entry(bytes: f.bytes, sum: try sum(of: f.url)) }
        return out
    }

    /// FNV-1a over the whole file, read in pieces so that a large scan does not fill the memory.
    private static func sum(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        var more = true
        while more {
            try pool {
                guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { more = false; return }
                data.withUnsafeBytes { for b in $0 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 } }
            }
        }
        return String(h, radix: 16)
    }

    private static func pool(_ body: () throws -> Void) rethrows {
        #if canImport(ObjectiveC)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    private static func checkSpace(_ bytes: Int, free: Int?) throws {
        guard let free, free < bytes + 200_000_000 else { return }
        func text(_ b: Int) -> String { String(format: "%.1f GB", Double(b) / 1e9) }
        throw Problem(text: "Not enough space on this iPhone. This needs \(text(bytes + 200_000_000)), and \(text(free)) is free.")
    }
}
