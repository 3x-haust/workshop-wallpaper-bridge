import Foundation

/// What a click on a wallpaper may open: a file, a folder or a website that the user chose in this app.
/// A wallpaper can ask for it by name, but never says itself what it is.
public struct WallpaperShortcut: Equatable, Sendable {
    public enum Kind: String, Sendable { case file, directory, website }
    public let kind: Kind, url: URL

    /// `text` is a path or the address of a website, as it was chosen or typed.
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 4096 else { return nil }
        if text.hasPrefix("/") {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: text, isDirectory: &isFolder) else { return nil }
            url = URL(filePath: text)
            // An app is a folder, but nobody sees it as one.
            kind = isFolder.boolValue && url.pathExtension.lowercased() != "app" ? .directory : .file
            return
        }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), host.contains(".") || host == "localhost" else { return nil }
        self.url = url; kind = .website
    }

    /// What scripts get to know of it.
    public static func note(_ text: String) -> [String: Any] {
        guard let shortcut = WallpaperShortcut(text) else { return ["isbound": false] }
        return ["isbound": true, "commandtype": shortcut.kind.rawValue, "file": shortcut.kind == .website ? shortcut.url.absoluteString : shortcut.url.lastPathComponent]
    }
}
