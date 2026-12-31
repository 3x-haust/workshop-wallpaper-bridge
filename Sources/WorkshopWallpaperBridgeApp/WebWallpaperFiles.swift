import Foundation
import WorkshopWallpaperCore

/// Files a person picked for a web wallpaper. The page may only read its own folder, so what it is meant to show is put
/// there under a hidden name; on the same disk that takes no room.
actor WebWallpaperFiles {
    struct Change: Equatable { var added: [String] = [], removed: [String] = [] }
    private struct Kept { var stamp: Date?, place: URL }

    static let folderName = ".wwb-files"
    static let maximumFiles = 20_000
    /// Files from another disk have to be copied.
    static let maximumCopied = 2 << 30

    private let root: URL
    private var folders: [String: String] = [:]
    private var kept: [String: [String: Kept]] = [:]
    private var decks: [String: [String]] = [:]
    private var shown: [String: URL] = [:]
    private var copied = 0

    init(project: URL) { root = project.standardizedFileURL.resolvingSymlinksInPath().appending(path: Self.folderName, directoryHint: .isDirectory) }

    /// As the page expects it after `file:///`: escaped, down to the colon of a drive.
    static func escaped(_ url: URL) -> String {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~/")
        return bare(url).addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
    static func bare(_ url: URL) -> String { String(url.path.drop { $0 == "/" }) }

    /// The page's name for one picked file; empty when there is none.
    func file(_ path: String, for property: String) -> String {
        clear(property)
        guard let source = Self.readable(path), let place = try? put(source, for: property) else { return "" }
        return Self.escaped(place)
    }

    /// Another folder starts anew.
    func open(_ path: String, for property: String) {
        guard folders[property] != path else { return }
        folders[property] = path.isEmpty ? nil : path
        kept[property] = nil; decks[property] = nil; shown[property] = nil
        clear(property)
    }

    /// Every file of the folder comes once before any comes again.
    func random(for property: String, kind: WallpaperUserFileKind) -> String {
        guard let folder = folders[property] else { return "" }
        for _ in 0..<8 {
            if decks[property]?.isEmpty != false { decks[property] = Self.files(in: folder, kind: kind).map(\.path).shuffled() }
            guard let next = decks[property]?.popLast() else { return "" }
            guard let source = Self.readable(next), let place = try? put(source, for: property) else { continue }
            // The page may still be fading from the one before.
            let older = shown[property]
            shown[property] = place
            if let older, older != place { retire(older, for: property) }
            return Self.bare(place)
        }
        return ""
    }
    private var retired: [String: URL] = [:]
    private func retire(_ place: URL, for property: String) {
        if let last = retired[property], last != place, last != shown[property] { try? FileManager.default.removeItem(at: last) }
        retired[property] = place
    }

    /// What changed in a folder the page wants to know all files of.
    func changes(for property: String, kind: WallpaperUserFileKind) -> Change {
        var change = Change(), before = kept[property] ?? [:], now: [String: Kept] = [:]
        for file in folders[property].map({ Self.files(in: $0, kind: kind) }) ?? [] {
            let stamp = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let old = before.removeValue(forKey: file.path) {
                if old.stamp == stamp { now[file.path] = old; continue }
                try? FileManager.default.removeItem(at: old.place)
            }
            guard let place = try? put(file, for: property) else { continue }
            now[file.path] = Kept(stamp: stamp, place: place)
            change.added.append(Self.escaped(place))
        }
        for old in before.values {
            change.removed.append(Self.escaped(old.place))
            try? FileManager.default.removeItem(at: old.place)
        }
        kept[property] = now
        change.removed.sort()
        return change
    }

    /// The names the page knows of a folder it no longer shows.
    func forget(_ property: String) -> [String] {
        defer { kept[property] = nil; clear(property) }
        return (kept[property] ?? [:]).values.map { Self.escaped($0.place) }.sorted()
    }

    private func clear(_ property: String) { try? FileManager.default.removeItem(at: folder(of: property)) }
    private func folder(of property: String) -> URL {
        root.appending(path: SystemWallpaperExtensionLibrary.choiceID(forAssetID: property), directoryHint: .isDirectory)
    }

    private func put(_ source: URL, for property: String) throws -> URL {
        let folder = folder(of: property)
        let place = folder.appending(path: SystemWallpaperExtensionLibrary.choiceID(forAssetID: source.path) + "-" + source.lastPathComponent)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
        guard clonefile(source.path, place.path, 0) != 0 else { return place }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard copied + size <= Self.maximumCopied else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.copyItem(at: source, to: place)
        copied += size
        return place
    }

    private static func readable(_ path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        let url = URL(filePath: path).resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true ? url : nil
    }

    static func files(in path: String, kind: WallpaperUserFileKind) -> [URL] {
        guard path.hasPrefix("/"), let walk = FileManager.default.enumerator(
            at: URL(filePath: path, directoryHint: .isDirectory), includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        let extensions = kind.fileExtensions
        var files: [URL] = []
        for case let url as URL in walk where files.count < maximumFiles && extensions.contains(url.pathExtension.lowercased()) {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(url) }
        }
        return files.sorted { $0.path < $1.path }
    }
}
