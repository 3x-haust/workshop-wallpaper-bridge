import Foundation
import WorkshopWallpaperCore

/// Files of one scene: its package first, then the wallpaper's folder, then the user's copied engine assets.
/// Nothing is written, and nothing outside those places is read.
final class SceneEngineResources {
    private let package: ScenePackage
    private let roots: [URL]
    private var jsonCache: [String: [String: Any]] = [:]
    private var includedBytes = 0
    /// Scenes are made where upper and lower case are the same.
    private let names: [String: ScenePackageEntry]

    init(sceneURL: URL, assetsDirectory: URL) throws {
        package = try ScenePackageReader().read(url: sceneURL)
        names = Dictionary(package.entries.map { ($0.path.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        roots = [sceneURL.deletingLastPathComponent(), assetsDirectory].map { $0.standardizedFileURL.resolvingSymlinksInPath() }
    }

    func data(_ path: String, limit: Int = 512 * 1024 * 1024) -> Data? {
        if let packed = package.data(forPath: path) ?? names[path.lowercased()].map(package.data(for:)) { return packed.count <= limit ? packed : nil }
        for root in roots {
            let file = root.appending(path: path).standardizedFileURL.resolvingSymlinksInPath()
            guard file.path.hasPrefix(root.path + "/"),
                  let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize, size <= limit else { continue }
            return try? Data(contentsOf: file, options: .mappedIfSafe)
        }
        return nil
    }

    func json(_ path: String) -> [String: Any]? {
        if let cached = jsonCache[path] { return cached }
        guard let data = data(path, limit: 8 * 1024 * 1024),
              let value = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else { return nil }
        jsonCache[path] = value
        return value
    }

    /// Effects of the engine keep their shaders beside them; `effect` is the folder of the effect being loaded.
    func shaderSource(_ name: String, effect: String? = nil) -> String? {
        if let repaired = repairedShader(name) { return repaired }
        let candidates = ["shaders/" + name] + (effect.map { [$0 + "/shaders/" + name] } ?? [])
        for path in candidates {
            if let data = data(path, limit: 1024 * 1024), let text = String(data: data, encoding: .utf8) { return text }
        }
        return nil
    }

    /// Some published effects no longer draw what they should; the engine's files bring a repaired one for older wallpapers.
    private func repairedShader(_ name: String) -> String? {
        let parts = name.split(separator: "/").map(String.init)
        guard let place = parts.firstIndex(of: "workshop"), place + 2 < parts.count, parts[place + 1].allSatisfy(\.isNumber), let file = parts.last else { return nil }
        let folder = "zcompat/scene/shaders/" + parts[place + 1]
        guard let rule = json(folder + "/config.json"), [rule["vert"], rule["frag"]].contains(where: { $0 as? String == file }) else { return nil }
        if let limit = (rule["maximumprojectid"] as? String).flatMap(UInt64.init), let own = projectID, own > limit { return nil }
        return data(folder + "/" + file, limit: 1024 * 1024).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The wallpaper's number in the workshop.
    private lazy var projectID: UInt64? = {
        let raw = json("project.json")?["workshopid"]
        return (raw as? String).flatMap(UInt64.init) ?? (raw as? NSNumber)?.uint64Value ?? UInt64(roots[0].lastPathComponent)
    }()

    func json(_ path: String, effect: String?) -> [String: Any]? {
        json(path) ?? effect.flatMap { json($0 + "/" + path) }
    }

    func texture(_ name: String, effect: String? = nil) -> Data? {
        for candidate in ["materials/" + name + ".tex", name + ".tex", name] {
            if let data = data(candidate) { return data }
        }
        guard let effect else { return nil }
        return data(effect + "/materials/" + name + ".tex")
    }
}

/// Reads the scene file's values, which may be plain, bound to a user property, scripted or animated.
struct SceneEngineValue {
    /// The value without its animation.
    private let initial: [Double]
    /// What it is now, if one of the user's settings decides it.
    private let live: Live?
    private final class Live {
        var value: [Double]
        let name: String, user: SceneEngineUser
        init(_ value: [Double], _ name: String, _ user: SceneEngineUser) { self.value = value; self.name = name; self.user = user }
    }
    var base: [Double] {
        guard let live else { return initial }
        live.user.read(live.name)
        return live.value
    }
    /// How it moves, if it does.
    let timeline: SceneEngineTimeline?
    var isAnimated: Bool { timeline != nil }

    init(_ raw: Any?, user: SceneEngineUser, fallback: [Double]) {
        func read() -> [Double] {
            let resolved = Self.numbers(Self.resolve(raw, user: user))
            return resolved.count == fallback.count ? resolved : resolved.count == 1 ? fallback.map { _ in resolved[0] } : fallback
        }
        initial = user.quietly(read)
        if user.isLoading, let name = SceneEngineUser.name(in: raw) {
            let live = Live(initial, name, user)
            self.live = live
            user.follow([raw]) { [weak live, unowned user] in live?.value = user.quietly(read) }
        } else { live = nil }
        let object = raw as? [String: Any], words = Self.numbers(object?["value"] as? String)
        timeline = (object?["animation"] as? [String: Any]).flatMap { SceneEngineTimeline($0, base: words.count >= 3 ? words : nil, count: fallback.count) }
    }

    /// For scripts, which start and stop it by name and read what it makes of the property it belongs to.
    func control(of property: String) -> [String: Any]? {
        timeline.map { $0.control(of: property).merging(["base": base]) { $1 } }
    }

    /// The value in one picture: a script that controls the animation has set its place.
    func value(at time: Double, _ changed: [String: Any], as property: String) -> [Double] {
        guard let timeline else { return base }
        let own = Self.number(changed["frame:" + property]) ?? timeline.leader.flatMap { Self.number(changed["frame:" + $0]) }
        return timeline.values(atFrame: own ?? timeline.frame(at: time))
    }

    func value(at time: Double) -> [Double] { timeline.map { $0.values(atFrame: $0.frame(at: time)) } ?? base }

    static func number(_ raw: Any?) -> Double? {
        switch raw {
        case let value as NSNumber: return value.doubleValue.isFinite ? value.doubleValue : nil
        case let value as String: return Double(value).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }

    static func numbers(_ raw: Any?) -> [Double] {
        if let text = raw as? String { return text.split { $0.isWhitespace || $0 == "," }.compactMap { Double($0) }.filter(\.isFinite) }
        if let list = raw as? [Any] { return list.compactMap(number) }
        return number(raw).map { [$0] } ?? []
    }

    /// `{"user": "name", "value": default}` follows the user's property; a condition turns it into a yes or no.
    static func resolve(_ raw: Any?, user: SceneEngineUser) -> Any? {
        guard let object = raw as? [String: Any] else { return raw }
        if let name = SceneEngineUser.name(in: raw) { user.read(name) }
        if let name = object["user"] as? String, let value = user[name] { return value }
        if let binding = object["user"] as? [String: Any], let name = binding["name"] as? String, let value = user[name] {
            guard let condition = binding["condition"] else { return value }
            return text(value) == text(condition)
        }
        return object["value"]
    }

    static func bool(_ raw: Any?, user: SceneEngineUser, fallback: Bool) -> Bool {
        switch resolve(raw, user: user) {
        case let value as NSNumber: return value.boolValue
        case let value as String: return ["1", "true"].contains(value.lowercased())
        default: return fallback
        }
    }

    /// What a text layer shows of a value.
    static func text(ofLetters raw: Any?) -> String { raw as? String ?? (raw as? NSNumber)?.stringValue ?? "" }

    static func text(_ raw: Any?) -> String {
        if let value = raw as? NSNumber {
            return CFGetTypeID(value) == CFBooleanGetTypeID() ? (value.boolValue ? "1" : "0") : value.stringValue
        }
        let value = raw as? String ?? ""
        return value == "true" ? "1" : value == "false" ? "0" : value
    }
}
