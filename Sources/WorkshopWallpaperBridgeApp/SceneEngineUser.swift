import Foundation

/// The settings of a wallpaper that its user can change, and everything in a scene that follows them while it runs.
final class SceneEngineUser: ExpressibleByDictionaryLiteral {
    private(set) var values: [String: Any]
    /// While a scene is loaded, what reads a setting either follows it from then on or is built with it for good.
    var isLoading = false
    private var quiet = 0
    /// Settings that something was built with; a change of one of them needs the scene loaded again.
    private(set) var fixed: Set<String> = []
    private var followers: [(names: Set<String>, change: () -> Void)] = []

    init(_ values: [String: Any]) { self.values = values }
    convenience init(dictionaryLiteral elements: (String, Any)...) { self.init(Dictionary(elements, uniquingKeysWith: { $1 })) }

    subscript(name: String) -> Any? { values[name] }

    /// The setting that a value of the scene's file asks for.
    static func name(in raw: Any?) -> String? {
        guard let user = (raw as? [String: Any])?["user"] else { return nil }
        return user as? String ?? (user as? [String: Any])?["name"] as? String
    }

    func read(_ name: String) { if isLoading, quiet == 0 { fixed.insert(name) } }

    /// Reads settings without being built with them; the caller follows them itself.
    func quietly<T>(_ read: () throws -> T) rethrows -> T {
        quiet += 1
        defer { quiet -= 1 }
        return try read()
    }

    /// Runs `change` whenever one of the settings that these values ask for is another one.
    func follow(_ raws: [Any?], _ change: @escaping () -> Void) {
        let names = Set(raws.compactMap(Self.name))
        if !names.isEmpty { followers.append((names, change)) }
    }

    func forget() { followers = [] }

    /// The names of what is different now, or nil if the scene has to be loaded again; then nothing has changed.
    func change(to new: [String: Any]) -> Set<String>? {
        let names = Set(values.keys).union(new.keys).filter { name in
            guard let old = values[name], let new = new[name] else { return true }
            return !(old as AnyObject).isEqual(new)
        }
        guard fixed.isDisjoint(with: names) else { return nil }
        values = new
        for follower in followers where !follower.names.isDisjoint(with: names) { follower.change() }
        return names
    }
}
