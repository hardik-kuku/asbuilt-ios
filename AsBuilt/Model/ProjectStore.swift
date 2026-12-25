import Foundation
import CryptoKit
import AsBuiltCore

/// Projects and scans live as plain folders in the app's Documents folder,
/// visible in the Files app (On My iPhone › AsBuilt › Projects).
///
///  Projects/<name>_<id>/project.json
///  Projects/<name>_<id>/references.json        digital meter distances
///  Projects/<name>_<id>/Scans/<date>_<kind>_<id>/scan.json, fused.ply, pass1.ply…, mesh.bin, checkup.json, Exports/
@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var projects: [ProjectRecord] = []
    /// Bumped on every save so views can refresh.
    @Published private(set) var revision = 0
    @Published var storageError: String? {
        didSet { if let storageError { Diagnostics.log("storage_error", ["message": storageError]) } }
    }

    let root: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = docs.appendingPathComponent("Projects", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            reload()
            Diagnostics.log("store_open", ["projects": projects.count, "ids": projects.map { Diagnostics.shortID($0.folderName) }])
        } catch { storageError = "Couldn't open project storage: \(error.localizedDescription)" }
    }

    func reload() {
        let dirs: [URL]
        do { dirs = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
        catch { storageError = "Couldn't read projects: \(error.localizedDescription)"; return }
        projects = dirs
            .compactMap { dir in
                guard var p = JSONIO.read(ProjectRecord.self, from: dir.appendingPathComponent("project.json")) else { return nil }
                // Where the project really is. The name in the file may be old, or come from somebody else's backup, and
                // deleting must never reach another folder.
                p.folderName = dir.lastPathComponent
                return p
            }
            .sorted { $0.createdAt > $1.createdAt }
        revision += 1
    }

    // MARK: Projects

    @discardableResult
    func createProject(_ details: ProjectDetails) -> ProjectRecord? {
        let d = details.cleaned
        let display = d.name.isEmpty ? "Project" : d.name
        let id = UUID()
        let folder = "\(FileNames.safe(display))_\(id.uuidString)"
        var record = ProjectRecord(id: id, name: display, createdAt: Date(), folderName: folder)
        Self.apply(d, to: &record)
        let url = root.appendingPathComponent(folder, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: url.appendingPathComponent("Scans", isDirectory: true), withIntermediateDirectories: true)
            try JSONIO.write(record, to: url.appendingPathComponent("project.json"))
        } catch { storageError = "Couldn't create project: \(error.localizedDescription)"; return nil }
        Diagnostics.log("project_created", ["project": Diagnostics.shortID(folder)])
        reload()
        return record
    }

    private static func apply(_ d: ProjectDetails, to record: inout ProjectRecord) {
        func optional(_ s: String) -> String? { s.isEmpty ? nil : s }
        record.address = optional(d.address)
        record.client = optional(d.client)
        record.notes = optional(d.notes)
    }

    /// Changes the name and details. The folder keeps its first name, so nothing inside it moves.
    /// False when the details could not be saved; `storageError` then says why.
    @discardableResult
    func update(_ project: ProjectRecord, _ details: ProjectDetails) -> Bool {
        let d = details.cleaned
        var record = current(project)
        if !d.name.isEmpty { record.name = d.name }
        Self.apply(d, to: &record)
        do {
            try JSONIO.write(record, to: url(for: project).appendingPathComponent("project.json"))
            reload()
            return true
        } catch { storageError = "Couldn't save the project details: \(error.localizedDescription)"; return false }
    }

    /// The last storage problem, for a screen that shows it itself. It is then not shown a second time.
    func takeError() -> String {
        defer { storageError = nil }
        return storageError ?? "The iPhone could not save it."
    }

    /// A file that is there but cannot be read is kept under another name before a new one takes its place.
    private func keepIfUnreadable<T: Decodable>(_ type: T.Type, at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path), JSONIO.read(type, from: url) == nil else { return }
        let copy = url.deletingPathExtension().appendingPathExtension("unreadable-\(FileNames.stamp()).json")
        try? FileManager.default.copyItem(at: url, to: copy)
        Diagnostics.log("unreadable_file_kept", ["file": url.lastPathComponent])
    }

    /// The project as it is now. A screen that is already open may hold an older copy.
    func current(_ project: ProjectRecord) -> ProjectRecord { projects.first { $0.id == project.id } ?? project }

    func deleteProject(_ project: ProjectRecord) {
        do {
            try FileManager.default.removeItem(at: url(for: project))
            Diagnostics.log("project_deleted", ["project": Diagnostics.shortID(project.folderName)])
            reload()
        }
        catch { storageError = "Couldn't delete project: \(error.localizedDescription)" }
    }

    // MARK: Backup

    /// Packs the whole project into one ZIP file. The project itself is only read.
    func backup(_ project: ProjectRecord) async throws -> URL {
        let dir = url(for: project), name = current(project).name, free = Diagnostics.freeBytes
        let short = Diagnostics.shortID(project.folderName)
        do {
            let zip = try await Task.detached(priority: .userInitiated) { try ProjectBackup.pack(dir, name: name, free: free) }.value
            Diagnostics.log("project_backup", ["project": short])
            return zip
        } catch {
            Diagnostics.log("project_backup_failed", ["project": short, "error": "\((error as NSError).domain) \((error as NSError).code)"])
            throw error
        }
    }

    /// Adds a backup, a ZIP file or a folder, as a new project. Projects that are here already are not touched.
    func restore(from folder: URL) async throws -> ProjectBackup.Restored {
        let root = root, names = Set(projects.map(\.name)), free = Diagnostics.freeBytes
        let done = try await Task.detached(priority: .userInitiated) {
            try ProjectBackup.restore(from: folder, into: root, names: names, free: free)
        }.value
        Diagnostics.log("project_restored", ["project": Diagnostics.shortID(done.record.folderName), "complete": done.isComplete])
        reload()
        return done
    }

    func url(for project: ProjectRecord) -> URL {
        root.appendingPathComponent(project.folderName, isDirectory: true)
    }

    func scansURL(for project: ProjectRecord) -> URL {
        url(for: project).appendingPathComponent("Scans", isDirectory: true)
    }

    // MARK: Scans

    func url(for scan: ScanRecord, in project: ProjectRecord) -> URL {
        scansURL(for: project).appendingPathComponent(scan.folderName, isDirectory: true)
    }

    func scans(in project: ProjectRecord) -> [ScanRecord] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: scansURL(for: project), includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return dirs
            .compactMap { dir in
                guard var s = JSONIO.read(ScanRecord.self, from: dir.appendingPathComponent("scan.json")) else { return recoveredRecord(at: dir) }
                s.folderName = dir.lastPathComponent // see reload()
                return s
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Scan folders whose capture screen is still open. Recovery skips them.
    private var activeScanFolders: Set<String> = []

    /// Called when a capture screen closes, however it closes.
    func endCapture(_ scan: ScanRecord) {
        activeScanFolders.remove(scan.folderName)
        revision += 1
    }

    /// A record for a scan folder that holds captured files but no scan.json (the record
    /// failed to save, or the app closed during capture), so the data stays visible in the app.
    private func recoveredRecord(at dir: URL) -> ScanRecord? {
        let name = dir.lastPathComponent
        guard !activeScanFolders.contains(name),
              (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return nil }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        guard files.contains(where: { !$0.hasPrefix(".") }) else { return nil }
        let parts = name.split(separator: "_")
        guard parts.count >= 4, let kind = ScanKind.allCases.first(where: { $0.shortName == parts[2] }) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let created = f.date(from: "\(parts[0])_\(parts[1])") ?? Date.distantPast
        let passes = files.filter { $0.hasPrefix("pass") && $0.hasSuffix(".ply") }.count
        return ScanRecord(id: Self.stableID(for: name), kind: kind, createdAt: created, folderName: name,
                          device: DeviceInfo.marketingName, deviceModel: DeviceInfo.modelIdentifier,
                          iosVersion: DeviceInfo.systemVersion, passCount: passes, pointCount: 0,
                          triangleCount: 0, voxelSize: nil, maxDepth: nil,
                          notes: "Recovered: the scan record was not saved after capture. Counts and capture settings are unknown; check the data before use.")
    }

    /// The same folder always gets the same id, so a recovered scan keeps its identity between refreshes.
    private static func stableID(for folder: String) -> UUID {
        let digest = Array(Insecure.MD5.hash(data: Data(folder.utf8)))
        return digest.withUnsafeBufferPointer { NSUUID(uuidBytes: $0.baseAddress) as UUID }
    }

    /// Creates the folder for a new scan. The record is saved once the scan succeeds.
    func newScan(kind: ScanKind, in project: ProjectRecord) throws -> (ScanRecord, URL) {
        let id = UUID()
        let folder = "\(FileNames.stamp())_\(kind.shortName)_\(id.uuidString)"
        let record = ScanRecord(id: id, kind: kind, createdAt: Date(), folderName: folder,
                                device: DeviceInfo.marketingName, deviceModel: DeviceInfo.modelIdentifier,
                                iosVersion: DeviceInfo.systemVersion, passCount: 0, pointCount: 0,
                                triangleCount: 0, voxelSize: nil, maxDepth: nil, notes: "")
        let url = scansURL(for: project).appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        activeScanFolders.insert(folder)
        Diagnostics.log("scan_started", ["kind": kind.shortName, "scan": Diagnostics.shortID(folder),
                                         "project": Diagnostics.shortID(project.folderName), "free_bytes": Diagnostics.freeBytes ?? -1])
        return (record, url)
    }

    func save(_ scan: ScanRecord, in project: ProjectRecord) {
        do { try persistScan(scan, in: project) }
        catch { storageError = "Couldn't save scan: \(error.localizedDescription)" }
    }

    /// The scan as it is on disk now. A screen that is already open may hold an older copy.
    func current(_ scan: ScanRecord, in project: ProjectRecord) -> ScanRecord {
        guard var now = JSONIO.read(ScanRecord.self, from: url(for: scan, in: project).appendingPathComponent("scan.json")) else { return scan }
        now.folderName = scan.folderName
        return now
    }

    /// Changes only the name and the notes. Does nothing when the scan was deleted or nothing changed.
    /// False when it could not be saved; `storageError` then says why.
    @discardableResult
    func update(_ scan: ScanRecord, in project: ProjectRecord, name: String? = nil, notes: String? = nil) -> Bool {
        let dir = url(for: scan, in: project)
        guard FileManager.default.fileExists(atPath: dir.path) else { return true }
        let old = current(scan, in: project)
        var new = old
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            new.name = trimmed.isEmpty ? nil : trimmed
        }
        if let notes { new.notes = notes }
        guard new != old else { return true }
        keepIfUnreadable(ScanRecord.self, at: dir.appendingPathComponent("scan.json"))
        do { try persistScan(new, in: project); return true }
        catch { storageError = "Couldn't save scan: \(error.localizedDescription)"; return false }
    }

    func persistScan(_ scan: ScanRecord, in project: ProjectRecord) throws {
        let dir = url(for: scan, in: project)
        do { try JSONIO.write(scan, to: dir.appendingPathComponent("scan.json")) }
        catch {
            Diagnostics.log("scan_save_failed", ["scan": Diagnostics.shortID(scan.folderName), "error": error.localizedDescription])
            throw error
        }
        var files: [String: Int] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            if let size = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(name).path))?[.size] as? Int { files[name] = size }
        }
        var fields: [String: Any] = ["kind": scan.kind.shortName, "scan": Diagnostics.shortID(scan.folderName),
                                     "project": Diagnostics.shortID(project.folderName), "passes": scan.passCount,
                                     "points": scan.pointCount, "triangles": scan.triangleCount, "files": files,
                                     "recovered": scan.isRecovered]
        if let v = scan.voxelSize { fields["voxel_m"] = v }
        if let d = scan.maxDepth { fields["max_depth_m"] = Double(d) }
        Diagnostics.log("scan_saved", fields)
        revision += 1
    }

    @discardableResult
    func deleteScan(_ scan: ScanRecord, in project: ProjectRecord) -> Bool {
        do {
            try FileManager.default.removeItem(at: url(for: scan, in: project))
            Diagnostics.log("scan_deleted", ["scan": Diagnostics.shortID(scan.folderName)])
            revision += 1
            return true
        }
        catch { storageError = "Couldn't delete scan: \(error.localizedDescription)"; return false }
    }

    // MARK: Field references and check-ups

    func references(for project: ProjectRecord) -> FieldReferences {
        JSONIO.read(FieldReferences.self, from: url(for: project).appendingPathComponent("references.json")) ?? FieldReferences()
    }

    /// The file with the measurements is there, but it is damaged.
    func referencesUnreadable(for project: ProjectRecord) -> Bool {
        let file = url(for: project).appendingPathComponent("references.json")
        return FileManager.default.fileExists(atPath: file.path) && JSONIO.read(FieldReferences.self, from: file) == nil
    }

    func save(_ references: FieldReferences, for project: ProjectRecord) {
        do {
            let file = url(for: project).appendingPathComponent("references.json")
            keepIfUnreadable(FieldReferences.self, at: file)
            try JSONIO.write(references, to: file)
            Diagnostics.log("references_saved", ["project": Diagnostics.shortID(project.folderName),
                                                 "measured": references.measuredItems.count,
                                                 "self_test": references.selfTestPassed,
                                                 "meter": references.meter?.name ?? "none"])
            revision += 1
        }
        catch { storageError = "Couldn't save your measurements: \(error.localizedDescription)" }
    }

    /// Works out all accuracy results of a project again, after its measured distances changed.
    func regrade(_ project: ProjectRecord) {
        let refs = references(for: project)
        for scan in scans(in: project) {
            guard var check = checkup(for: scan, in: project), !check.matches.isEmpty, check.grade(with: refs) else { continue }
            save(check, for: scan, in: project)
        }
    }

    func checkup(for scan: ScanRecord, in project: ProjectRecord) -> ScanCheckup? {
        let dir = url(for: scan, in: project)
        guard var check = JSONIO.read(ScanCheckup.self, from: dir.appendingPathComponent("checkup.json")) else { return nil }
        guard !check.matches.isEmpty else { return check }
        // A decision about a held part writes the points again. What was read from the older points is not valid then.
        let points = check.matches.contains { $0.points != nil } ? ScanStamp.ofScan(in: dir) : nil
        var rebuilt: Date?
        if check.matches.contains(where: { $0.points == nil }),
           FileManager.default.fileExists(atPath: dir.appendingPathComponent("fused-original.ply").path) {
            rebuilt = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("fused.ply").path))?[.modificationDate] as? Date
        }
        let refs = references(for: project)
        if check.compare(points: points, rebuilt: rebuilt) { check.grade(with: refs) }
        return check.current(with: refs)
    }

    /// What may be said about the accuracy of a scan.
    func accuracy(of scan: ScanRecord, in project: ProjectRecord) -> AccuracyReport {
        AccuracyReport(checkup(for: scan, in: project), references(for: project))
    }

    func save(_ checkup: ScanCheckup, for scan: ScanRecord, in project: ProjectRecord) {
        do {
            try JSONIO.write(checkup, to: url(for: scan, in: project).appendingPathComponent("checkup.json"))
            var fields: [String: Any] = ["scan": Diagnostics.shortID(scan.folderName), "grade": "none"]
            if let r = checkup.result {
                let report = AccuracyReport(checkup, references(for: project))
                fields["grade"] = report.status == .hold ? "HOLD" : report.grade?.rawValue ?? (r.isEnough ? "not complete" : "too few")
                fields["checks"] = r.count
                if let e = report.estimatedError { fields["u95_mm"] = e * 1000 }
                fields["holds"] = r.holds ?? []
            }
            Diagnostics.log("checkup_saved", fields)
            revision += 1
        }
        catch { storageError = "Couldn't save accuracy check: \(error.localizedDescription)" }
    }
}
