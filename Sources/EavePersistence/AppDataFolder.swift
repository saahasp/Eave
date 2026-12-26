import Foundation

/// The app's folder inside Application Support or Caches. Releases before the Eave name kept their data in a
/// folder called "JARVIS"; the first launch after the rename moves that folder to "Eave" so nothing is lost.
public enum AppDataFolder {
    public static let name = "Eave"
    static let legacyName = "JARVIS"

    /// `base/Eave`, after moving `base/JARVIS` there if only the legacy folder exists.
    public static func url(in base: URL, fileManager: FileManager = .default) -> URL {
        let current = base.appending(path: name, directoryHint: .isDirectory)
        let legacy = base.appending(path: legacyName, directoryHint: .isDirectory)
        if !fileManager.fileExists(atPath: current.path(percentEncoded: false)),
           fileManager.fileExists(atPath: legacy.path(percentEncoded: false)) {
            try? fileManager.moveItem(at: legacy, to: current)
        }
        return current
    }
}
