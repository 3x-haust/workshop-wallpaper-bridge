import Foundation

/// A value the user can give a wallpaper's own property.
public enum WallpaperPropertyValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    init?(json: Any?) {
        switch json {
        case let value as NSNumber:
            self = CFGetTypeID(value) == CFBooleanGetTypeID() ? .bool(value.boolValue) : .number(value.doubleValue)
        case let value as String: self = .string(value)
        default: return nil
        }
    }

    public var json: Any {
        switch self {
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        }
    }

    /// The scene renderer takes values as text.
    public var argument: String {
        switch self {
        case .bool(let value): value ? "1" : "0"
        case .number(let value): value == value.rounded() && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case .string(let value): value
        }
    }
}

/// One entry of `general.properties` in a wallpaper's project.json.
public struct WallpaperPropertyDefinition: Identifiable, Equatable, Sendable {
    public enum Control: Equatable, Sendable {
        case toggle
        case slider(range: ClosedRange<Double>, step: Double)
        case combo([Option])
        case color
        case text
        case file(WallpaperUserFileKind)
        case folder(WallpaperUserFileKind)
        /// Something of the user's that a click on the wallpaper opens.
        case shortcut
        /// A heading or note without a value.
        case label
    }

    public struct Option: Equatable, Sendable {
        public let label: String
        public let value: String
    }

    public let id: String
    public let label: String
    public let control: Control
    public let defaultValue: WallpaperPropertyValue?
    public let condition: String?

    public static func load(projectDirectory: URL, languageCode: String = "en") -> [WallpaperPropertyDefinition] {
        let general = WallpaperProjectFile.general(at: projectDirectory)
        guard let properties = general["properties"] as? [String: [String: Any]] else { return [] }
        let tables = general["localization"] as? [String: [String: String]] ?? [:]
        let table = tables.first { $0.key.lowercased().hasPrefix(languageCode.lowercased()) }?.value ?? [:]
        let fallback = tables.first { $0.key.lowercased().hasPrefix("en") }?.value ?? [:]
        func text(_ value: Any?) -> String {
            guard let value = value as? String else { return "" }
            return plainText(table[value] ?? fallback[value] ?? value)
        }
        return properties
            .sorted { lhs, rhs in
                let left = (lhs.value["order"] ?? lhs.value["index"]) as? Double ?? 0
                let right = (rhs.value["order"] ?? rhs.value["index"]) as? Double ?? 0
                return left == right ? lhs.key < rhs.key : left < right
            }
            .compactMap { key, entry in
                let control: Control
                switch (entry["type"] as? String)?.lowercased() {
                case "bool": control = .toggle
                case "slider":
                    let minimum = entry["min"] as? Double ?? 0, maximum = entry["max"] as? Double ?? 100
                    guard minimum.isFinite, maximum.isFinite, minimum < maximum else { return nil }
                    let step = entry["step"] as? Double ?? (entry["fraction"] as? Bool == true ? 0.01 : 1)
                    // Some authors leave a step wider than the whole range, which would allow one value only.
                    let usable = step.isFinite && step > 0 ? step : 1
                    control = .slider(range: minimum...maximum, step: usable < maximum - minimum ? usable : (maximum - minimum) / 100)
                case "combo":
                    let options = (entry["options"] as? [[String: Any]] ?? []).compactMap { option in
                        WallpaperPropertyValue(json: option["value"]).map { Option(label: text(option["label"]), value: $0.argument) }
                    }
                    guard !options.isEmpty else { return nil }
                    control = .combo(options)
                case "color": control = .color
                case "textinput": control = .text
                case "file": control = .file(WallpaperUserFileKind(entry["fileType"] ?? entry["filetype"]))
                case "scenetexture": control = .file(.image)
                case "directory": control = .folder(WallpaperUserFileKind(entry["fileType"] ?? entry["filetype"]))
                case "usershortcut": control = .shortcut
                case "text", "title", "group", nil: control = .label
                default: return nil
                }
                let label = text(entry["text"])
                if control == .label, label.isEmpty { return nil }
                return WallpaperPropertyDefinition(
                    id: key, label: label.isEmpty ? key : label, control: control,
                    defaultValue: control == .shortcut ? nil : WallpaperPropertyValue(json: entry["value"]), condition: entry["condition"] as? String
                )
            }
    }

    /// Labels are HTML fragments.
    private static func plainText(_ value: String) -> String {
        guard value.contains("<") || value.contains("&") else { return value.trimmingCharacters(in: .whitespacesAndNewlines) }
        var text = value.replacingOccurrences(of: "<br[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        for (entity, character) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&amp;": "&"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What cannot be evaluated stays visible.
    public func isVisible(values: [String: WallpaperPropertyValue]) -> Bool {
        guard let condition, !condition.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        return WallpaperCondition.evaluate(condition, values: values) ?? true
    }
}

/// What a wallpaper lets people pick for it.
public enum WallpaperUserFileKind: Equatable, Sendable {
    case image, video
    public init(_ value: Any?) { self = (value as? String)?.lowercased() == "video" ? .video : .image }
    public var fileExtensions: Set<String> {
        switch self {
        case .image: ["jpg", "jpeg", "jfif", "png", "apng", "bmp", "gif", "svg", "webp"]
        case .video: ["webm", "ogg", "ogv", "mp4", "m4v", "mov"]
        }
    }
}

public enum WallpaperProjectFile {
    public static func general(at root: URL) -> [String: Any] { object(at: root)["general"] as? [String: Any] ?? [:] }

    /// Reads only the project's own bounded, non-symlink file.
    public static func object(at root: URL) -> [String: Any] {
        let directory = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = directory.appending(path: "project.json")
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.path,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
              let data = try? Data(contentsOf: url),
              let project = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return project
    }
}
