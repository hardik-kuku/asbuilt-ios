import Foundation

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

    /// Copies the project into `work` and adds the list. Returns the folder to be packed.
    static func stage(_ project: URL, in work: URL, free: Int?) throws -> URL {
        let bytes = try files(in: project).reduce(0) { $0 + $1.bytes }
        try checkSpace(2 * bytes, free: free) // the copy and the packed file
        let copy = work.appendingPathComponent(project.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: project, to: copy)
        try? FileManager.default.removeItem(at: copy.appendingPathComponent(listName))
        let source = try list(of: project), copied = try list(of: copy)
        guard source == copied else { throw Problem(text: "The project changed while the backup was made. Close all scans and try again.") }
        try JSONIO.write(List(made: Date(), files: copied), to: copy.appendingPathComponent(listName))
        return copy
    }

    // MARK: Restore

    /// Copies a backup folder into `root` as a new project.
    static func restore(from picked: URL, into root: URL, names: Set<String>, free: Int?) throws -> Restored {
        let fm = FileManager.default
        let source = try projectFolder(in: picked)
        guard var record = JSONIO.read(ProjectRecord.self, from: source.appendingPathComponent("project.json")) else {
            throw Problem(text: "This folder is not an AsBuilt project, or its project file is damaged.")
        }
        let found = try files(in: source)
        try checkSpace(found.reduce(0) { $0 + $1.bytes }, free: free)
        let work = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        try fm.copyItem(at: source, to: work)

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
        } else {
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
