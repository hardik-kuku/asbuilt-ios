import Foundation

/// Takes what a person typed out of diagnostics, both when a line is written and again when the log is shared.
enum DiagnosticsText {
    static func clean(_ fields: [String: Any]) -> [String: Any] {
        var out = fields.mapValues { ($0 as? String).map(withoutFolderNames) ?? $0 }
        // The reasons of a held check-up begin with the name the user gave the measured distance.
        if let holds = out["holds"] as? [String] { out["holds"] = holds.map(withoutLeadingName) }
        return out
    }

    /// A whole log. A line that cannot be read is left out, because nobody can say what is in it.
    static func clean(log: Data) -> Data {
        var out = Data()
        for line in log.split(separator: 0x0A) {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: clean(object), options: [.sortedKeys]) else { continue }
            out.append(data)
            out.append(0x0A)
        }
        return out
    }

    /// Folder names begin with the project name, and messages of the system quote whole paths.
    private static let folderName = try? NSRegularExpression(
        pattern: "[^/\\\\\"“”‘’']{0,60}_([0-9A-Fa-f]{8})-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")

    /// The same text with every project or scan folder cut down to its short id.
    static func withoutFolderNames(_ text: String) -> String {
        guard let folderName else { return text }
        return folderName.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "P-$1")
    }

    /// The reason without the typed name before it. The name can contain a colon too, so the app's own words are looked for.
    static func withoutLeadingName(_ reason: String) -> String {
        for start in [": scan ", ": passes ", ": the points ", ": your readings "] {
            if let found = reason.range(of: start, options: .backwards) { return String(reason[found.lowerBound...].dropFirst(2)) }
        }
        return "reason not shown"
    }
}
