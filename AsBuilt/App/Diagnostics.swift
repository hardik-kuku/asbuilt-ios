import Foundation
import UIKit

/// Field diagnostics for test builds.
///
/// Appends one JSON object per line to Documents/Diagnostics/asbuilt-log.jsonl: app launches,
/// screen phase changes, crashes detected at the next launch, memory and heat warnings, scans
/// started, saved and discarded, repeat-pass reviews, tracking and light changes, check-ups and
/// storage errors. When the user taps Share diagnostics, inventory.json lists every project file
/// with its size, first bytes and PLY header, and for the app's own JSON files a short summary.
///
/// Recorded: counts, settings, results of checks and sizes the app measured (for example the drawn and
/// the scanned length of a wall). Not recorded: point clouds, positions, images, and anything a person
/// typed, such as project, client, address, scan or measurement names. Projects appear by the first
/// 8 characters of their id. Nothing leaves the phone unless the user shares the files.
enum Diagnostics {
    static let directory: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Diagnostics", isDirectory: true)
    static var logURL: URL { directory.appendingPathComponent("asbuilt-log.jsonl") }
    static var previousLogURL: URL { directory.appendingPathComponent("asbuilt-log.1.jsonl") }
    static var inventoryURL: URL { directory.appendingPathComponent("inventory.json") }
    private static var markerURL: URL { directory.appendingPathComponent("session-open.txt") }

    /// Identifies one app run in the log.
    static let session = String(UUID().uuidString.prefix(8))
    private static let lock = NSLock()
    private static let maxBytes = 2_000_000
    private static var started = false
    private static var observers: [NSObjectProtocol] = []

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    // MARK: Writing

    static func log(_ event: String, _ fields: [String: Any] = [:]) {
        lock.lock()
        defer { lock.unlock() }
        var object = DiagnosticsText.clean(fields)
        object["ev"] = event
        object["s"] = session
        object["t"] = stamp.string(from: Date())
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > maxBytes {
            try? fm.removeItem(at: previousLogURL)
            try? fm.moveItem(at: logURL, to: previousLogURL)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    /// First 8 characters of the UUID that ends a project or scan folder name.
    static func shortID(_ folder: String) -> String { String(folder.suffix(36).prefix(8)) }

    static var freeBytes: Int? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.map { Int($0) }
    }

    static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    // MARK: Session

    /// Call once when the first screen appears. Reports a previous run that ended while the app
    /// was on screen (crash, memory kill or freeze), because only that leaves the marker behind.
    static func startSession(device: String, model: String, ios: String, lidar: Bool) {
        guard !started else { return }
        started = true
        if let previous = try? String(contentsOf: markerURL, encoding: .utf8) {
            log("previous_session_unclean", ["previous": previous.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
        let info = Bundle.main.infoDictionary ?? [:]
        var fields: [String: Any] = [
            "app_version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "device": device, "model": model, "ios": ios, "lidar": lidar,
            "ram_bytes": Int(ProcessInfo.processInfo.physicalMemory),
            "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermal": thermalName(ProcessInfo.processInfo.thermalState)
        ]
        if let free = freeBytes { fields["free_bytes"] = free }
        log("launch", fields)
        markOpen()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            var f: [String: Any] = [:]
            if let free = freeBytes { f["free_bytes"] = free }
            log("memory_warning", f)
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            log("thermal", ["state": thermalName(ProcessInfo.processInfo.thermalState)])
        })
    }

    static func phase(_ name: String) {
        log("phase", ["phase": name])
        if name == "background" { try? FileManager.default.removeItem(at: markerURL) }
        else if name == "active" { markOpen() }
    }

    private static func markOpen() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? session.write(to: markerURL, atomically: true, encoding: .utf8)
    }

    // MARK: Sharing

    /// Writes inventory.json for Documents/Projects and Documents/SpanChecks and returns the
    /// files to share.
    static func prepareShare(projectsRoot: URL) -> [URL] {
        var fields: [String: Any] = [:]
        if let free = freeBytes { fields["free_bytes"] = free }
        log("share_diagnostics", fields)
        let docs = projectsRoot.deletingLastPathComponent()
        var files: [[String: Any]] = []
        for top in ["Projects", "SpanChecks"] {
            let base = docs.appendingPathComponent(top, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { continue }
            for case let url as URL in walker {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                files.append(describe(url))
            }
        }
        let inventory: [String: Any] = ["generated": stamp.string(from: Date()), "session": session,
                                        "free_bytes": freeBytes ?? -1, "files": files]
        if JSONSerialization.isValidJSONObject(inventory),
           let data = try? JSONSerialization.data(withJSONObject: inventory, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: inventoryURL, options: .atomic)
        }
        return [logURL, previousLogURL].compactMap(cleanCopy) + [inventoryURL].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The log as it may leave the phone. Versions before 0.3.0 (7) wrote folder names and the names of measured
    /// distances into it, so every line is cleaned once more. The log on the phone stays as it is.
    private static func cleanCopy(_ url: URL) -> URL? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diagnostics", isDirectory: true)
        let out = folder.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { try DiagnosticsText.clean(log: data).write(to: out, options: .atomic); return out } catch { return nil }
    }

    private static func describe(_ url: URL) -> [String: Any] {
        let full = url.pathComponents
        var parts = full.firstIndex(of: "Documents").map { Array(full[($0 + 1)...]) } ?? [url.lastPathComponent]
        if parts.first == "Projects", parts.count > 1 { parts[1] = "P-" + shortID(parts[1]) }
        if parts.contains("Exports"), let last = parts.last { parts[parts.count - 1] = exportName(last) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1
        var entry: [String: Any] = ["path": parts.joined(separator: "/"), "bytes": size]
        let head = (try? FileHandle(forReadingFrom: url)).flatMap { handle -> Data? in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 2048)
        } ?? Data()
        entry["magic"] = String(head.prefix(8).map { $0 >= 32 && $0 < 127 ? Character(UnicodeScalar($0)) : "." })
        let ext = url.pathExtension.lowercased()
        if ext == "ply" {
            let text = String(decoding: head, as: UTF8.self)
            if let end = text.range(of: "end_header") { entry["ply_header"] = String(text[..<end.lowerBound]) }
        }
        if ext == "json" {
            let object = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
            entry["json_valid"] = object != nil
            if let object, let kept = summary(of: url.lastPathComponent, object, isSpanCheck: parts.first == "SpanChecks") {
                entry["json"] = kept
            }
        }
        return entry
    }

    /// What may leave the phone of a JSON file: counts, settings and results of checks. Never positions, names or
    /// typed text. Files that are not listed here, such as the drawn room and exported reports, give nothing.
    private static func summary(of file: String, _ object: Any, isSpanCheck: Bool) -> Any? {
        func kept(_ d: [String: Any], _ keys: [String]) -> [String: Any] { d.filter { keys.contains($0.key) } }
        let dict = object as? [String: Any], list = object as? [Any]
        if isSpanCheck {
            guard let dict else { return nil }
            var out = kept(dict, ["date", "device", "os", "firstMetres", "secondMetres", "referenceMetres", "toleranceMetres",
                                  "repeatLimitMetres", "marksConfirmed", "result"])
            let ends = (dict["endpoints"] as? [[String: Any]]) ?? []
            // What the sensor delivered at each mark, without where the phone or the mark was.
            out["endpoints"] = ends.map { kept($0, ["session", "frameTimestamp", "depth", "depthPatch", "depthX", "depthY", "depthWidth", "depthHeight"]) }
            return out
        }
        switch file {
        case "scan.json":
            return dict.map { kept($0, ["kind", "createdAt", "device", "deviceModel", "iosVersion", "passCount", "pointCount",
                                        "triangleCount", "voxelSize", "maxDepth"]) }
        case "project.json":
            return dict.map { kept($0, ["createdAt"]) }
        case "pass-review.json":
            let keys = ["number", "overlap", "included", "message", "consistentAreas", "newAreas", "heldAreas", "largestShift"]
            return list.map { $0.compactMap { ($0 as? [String: Any]).map { kept($0, keys) } } }
        case "checkup.json":
            guard let dict else { return nil }
            var out: [String: Any] = ["matches": (dict["matches"] as? [Any])?.count ?? 0]
            if var result = dict["result"] as? [String: Any] {
                if let holds = result["holds"] as? [String] { result["holds"] = holds.map(DiagnosticsText.withoutLeadingName) }
                out["result"] = result
            }
            return out
        case "references.json":
            guard let dict else { return nil }
            let items = (dict["items"] as? [[String: Any]]) ?? []
            var out: [String: Any] = ["items": items.count, "readings": items.map { ($0["readings"] as? [Any])?.count ?? 0 },
                                      "self_test_readings": (dict["selfTest"] as? [Any])?.count ?? 0]
            if let meter = dict["meter"] { out["meter"] = meter }
            return out
        case "elements.json", "elements-edited.json":
            guard let list else { return nil }
            var kinds: [String: Int] = [:]
            for e in list { kinds[((e as? [String: Any])?["kind"] as? String) ?? "?", default: 0] += 1 }
            return ["count": list.count, "kinds": kinds]
        case "held-review.json":
            return ["decisions": ((dict?["entries"]) as? [Any])?.count ?? 0]
        case "walk.json":
            return ["points": ((dict?["points"]) as? [Any])?.count ?? 0]
        case "settings.json":
            return dict.map { kept($0, ["voxelSize", "maxDepth"]) }
        default:
            return nil
        }
    }

    /// Export file names start with the project name: keep only the format suffix.
    private static func exportName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var kept = ""
        if let r = stem.range(of: "_UNREVIEWED") { kept = String(stem[r.lowerBound...]) }
        else if let last = stem.split(separator: "_").last, stem.contains("_"),
                ["cloud", "mesh", "plan", "report", "model"].contains(String(last)) { kept = "_" + String(last) }
        return "export" + kept + (ext.isEmpty ? "" : "." + ext)
    }
}
