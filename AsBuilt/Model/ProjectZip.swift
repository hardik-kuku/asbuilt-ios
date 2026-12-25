import Foundation

/// Packs a project for sharing. iOS makes the ZIP file itself; the Files app opens it again with a tap.
enum ProjectZip {
    /// Returns the ZIP file in the temporary folder. The project is only read.
    static func make(_ project: URL, name: String, free: Int?) throws -> URL {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("backup", isDirectory: true)
        try? fm.removeItem(at: base) // an older backup that was shared already
        let work = base.appendingPathComponent("work", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let folder = try ProjectBackup.stage(project, in: work, free: free)
        let out = base.appendingPathComponent("\(FileNames.safe(name)) backup \(FileNames.stamp()).zip")
        var coordination: NSError?
        var failure: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordination) { zip in
            // The packed file is gone when this block ends.
            do { try fm.copyItem(at: zip, to: out) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        let bytes = ((try? fm.attributesOfItem(atPath: out.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard bytes > 0 else { throw ProjectBackup.Problem(text: "The iPhone could not pack the backup.") }
        return out
    }
}
