import CryptoKit
import Foundation

/// What the scripts of a scene keep between starts: one part for each display and one that all displays share.
final class SceneScriptStorage {
    private let folder: URL
    private let files: [String: String]

    init(project: URL, display: UUID?, root: URL = SceneScriptStorage.root) {
        let name = SHA256.hash(data: Data(project.standardizedFileURL.path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        folder = root.appending(path: name)
        files = ["global": "global.json", "screen": "\(display?.uuidString ?? "screen").json"]
    }

    static var root: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/WorkshopWallpaperBridge/SceneStorage") }

    func load() -> [String: [String: String]] {
        files.compactMapValues { file in
            guard let data = try? Data(contentsOf: folder.appending(path: file)), data.count <= 1_048_576 else { return nil }
            return try? JSONDecoder().decode([String: String].self, from: data)
        }
    }

    func save(_ changed: [String: [String: String]]) {
        for (place, values) in changed {
            guard let file = files[place], let data = try? JSONEncoder().encode(values), data.count <= 1_048_576 else { continue }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appending(path: file), options: .atomic)
        }
    }
}
