import Foundation

/// Why a ZIP file could not be written or read, in words for the user.
/// Errors of the file system itself, such as a full disk or a missing file, are passed on unchanged.
public enum ArchiveError: Error, Hashable, CustomStringConvertible {
    // Writing
    case fileExists(String)
    case notAFile(String)
    case changedWhileCopying(String)
    case alreadyComplete
    case incomplete

    // Reading
    case notAnArchive
    case cutOff
    case damaged
    case damagedFile(String)
    case overlappingFiles
    case splitArchive
    case tooManyFiles
    case encrypted(String)
    case unsupportedMethod(String, Int)
    case tooLarge(String)
    case notInArchive(String)
    case cancelled

    // Both
    case unsafePath(String)
    case duplicate(String)

    public var description: String {
        switch self {
        case .fileExists(let name): return "\(quoted(name)) already exists. Nothing was replaced."
        case .notAFile(let name): return "\(quoted(name)) is a folder or a link, not a file."
        case .changedWhileCopying(let name): return "\(quoted(name)) changed while it was being copied. Please try again."
        case .alreadyComplete: return "This ZIP file is already complete. Nothing more can be added."
        case .incomplete: return "This ZIP file could not be written completely. Please delete it and make a new one."
        case .notAnArchive: return "This is not a ZIP file."
        case .cutOff: return "The end of this ZIP file is missing. Please copy or download it again."
        case .damaged: return "This ZIP file is damaged."
        case .damagedFile(let name): return "\(quoted(name)) in this ZIP file is damaged."
        case .overlappingFiles: return "Files in this ZIP file overlap. It is damaged or was made to do harm."
        case .splitArchive: return "This is one part of a split archive. Please make it again as a single ZIP file."
        case .tooManyFiles: return "This ZIP file has too many files."
        case .encrypted(let name): return "\(quoted(name)) is locked with a password. Please make the ZIP file again without one."
        case .unsupportedMethod(let name, let method):
            return "\(quoted(name)) was packed in a way this app cannot read (method \(method)). "
                + "Please make the ZIP file again with the usual method, Deflate."
        case .tooLarge(let name): return "\(quoted(name)) is too large to open here."
        case .notInArchive(let name): return "\(quoted(name)) is not in this ZIP file."
        case .cancelled: return "Unpacking was stopped."
        case .unsafePath(let name): return "\(quoted(name)) is not allowed as a file name in a ZIP file."
        case .duplicate(let name): return "The ZIP file has \(quoted(name)) twice."
        }
    }

    /// Names come from files of unknown origin: no line breaks and no endless text in a message.
    private func quoted(_ name: String) -> String {
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter { !ZipFormat.isControl($0) }))
        return visible.count > 80 ? "\"…\(visible.suffix(80))\"" : "\"\(visible)\""
    }
}

extension ArchiveError: LocalizedError {
    public var errorDescription: String? { description }
}
