import AppKit
import WorkshopWallpaperCore

@MainActor
final class SceneScriptSession {
    private let process = SceneScriptProcess()
    private var configuration: [String: Any]?
    private var inFlight = false
    private var closed = false
    private var generation = 0
    private var suspended = false
    private var previousTime: TimeInterval = 0
    private var previousSize: [Double]?
    private var pendingResponse: Data?
    var onChanges: (([[String: Any]]) -> Void)?
    var onObjectChanges: (([[String: Any]]) -> Void)?
    /// Layers a script added, and the drawing order once it changes.
    var onStructure: (([[String: Any]], [Int]?) -> Void)?
    /// Sounds, particles and films a script starts or stops, and where it put the camera.
    var onCommands: (([[String: Any]]) -> Void)?
    var onCamera: (([String: Any]) -> Void)?
    /// Settings of the scene itself, shapes that scripts build, and what they want to keep between starts.
    var onScene: (([String: Any]) -> Void)?
    var onMeshes: (([[String: Any]]) -> Void)?
    var onStorage: (([String: [String: String]]) -> Void)?
    private var late: [[String: Any]] = [], changes: [[String: Any]] = []
    var onDiagnostic: ((String) -> Void)?
    /// After every answer, and when the session gives up.
    var onStep: (() -> Void)?
    /// Whether an answer is still to come.
    var isRunning: Bool { inFlight }

    init(plan: SceneRenderPlan, projectURL: URL) {
        configuration = Self.configuration(plan: plan, projectURL: projectURL)
    }

    init(configuration: [String: Any]) { self.configuration = configuration }

    static func configuration(plan: SceneRenderPlan, projectURL: URL) -> [String: Any] {
        func vector(_ v: SceneVector3) -> [Double] { [v.x, v.y, v.z] }
        func property(_ v: SceneScriptPropertyValue) -> Any {
            switch v { case .bool(let b): b; case .number(let n): n; case .string(let s): s }
        }
        let layers: [[String: Any]] = plan.runtimeLayers.prefix(256).map { layer in
            var scripts = layer.scripts
            if scripts[.text] == nil { scripts[.text] = layer.text?.script }
            let bindings: [[String: Any]] = scripts.sorted { $0.key.rawValue < $1.key.rawValue }.map { key, script in
                ["property": key.rawValue, "source": script.source, "properties": script.properties.mapValues(property)]
            }
            let color = layer.text?.color ?? layer.color
            return ["id": layer.id, "name": layer.name, "size": [layer.size.width, layer.size.height],
                    "values": ["origin": vector(layer.origin), "scale": vector(layer.scale), "angles": vector(layer.angles),
                               "alpha": layer.alpha, "visible": layer.visible, "text": layer.text?.value ?? "",
                               "color": [color.red, color.green, color.blue]], "scripts": bindings]
        }
        return ["canvasSize": [plan.canvasSize.width, plan.canvasSize.height], "layers": layers,
                "userProperties": projectProperties(at: projectURL), "language": Locale.current.language.languageCode?.identifier ?? "en"]
    }

    /// The project's defaults with the user's changes on top.
    static func projectProperties(at root: URL) -> [String: Any] {
        let properties = WallpaperProjectFile.general(at: root)["properties"] as? [String: [String: Any]] ?? [:]
        let changed = WallpaperPropertyOverrides.shared.properties(projectDirectory: root)
        var values = properties.compactMapValues { $0["value"] }.merging(changed.mapValues(\.json)) { $1 }
        for (name, property) in properties where isShortcut(property) { values[name] = WallpaperShortcut.note(changed[name]?.argument ?? "") }
        return values
    }

    private static func isShortcut(_ property: [String: Any]) -> Bool { (property["type"] as? String)?.lowercased() == "usershortcut" }

    /// What the user chose for a click that a script reports.
    static func shortcut(_ name: String, at root: URL) -> WallpaperShortcut? {
        guard let property = (WallpaperProjectFile.general(at: root)["properties"] as? [String: [String: Any]])?[name], isShortcut(property) else { return nil }
        return WallpaperPropertyOverrides.shared.properties(projectDirectory: root)[name].flatMap { WallpaperShortcut($0.argument) }
    }

    /// Settings the user has changed, and the values of the scene that follow them.
    func change(_ changes: [String: Any]) { self.changes.append(changes) }

    /// What the engine found in the files of layers that scripts made.
    func append(layers: [[String: Any]]) { if late.count < 4096 { late += layers } }

    /// The kinds of the project's settings, by name.
    static func propertyTypes(at root: URL) -> [String: String] {
        (WallpaperProjectFile.general(at: root)["properties"] as? [String: [String: Any]] ?? [:]).compactMapValues { $0["type"] as? String }
    }

    @discardableResult
    func advance(frame: [String: Any]) -> Bool {
        guard !closed, !suspended, !inFlight else { return false }
        inFlight = true
        let token = generation
        let isFirst = configuration != nil
        let time = frame["time"] as? Double ?? 0
        let size = frame["screen"] as? [Double] ?? []
        var frame = frame
        frame["frameTime"] = max(0, time - previousTime)
        var request: [String: Any] = ["frame": frame, "resized": previousSize != nil && previousSize != size]
        if let configuration { request["configure"] = configuration } else {
            if !late.isEmpty { request["append"] = late; late = [] }
            if !changes.isEmpty {
                let next = changes.removeFirst()
                request["changed"] = next["changed"]; request["rebased"] = next["rebased"]
            }
        }
        guard JSONSerialization.isValidJSONObject(request),
              let data = try? JSONSerialization.data(withJSONObject: request) else {
            inFlight = false
            fail("Invalid scene input.")
            return false
        }
        configuration = nil
        previousTime = time
        previousSize = size
        Task { [weak self, process] in
            do {
                let response = try await process.exchange(data, timeout: isFirst ? 10 : 2)
                guard let self, !self.closed, self.generation == token else { return }
                self.inFlight = false
                if self.suspended { self.pendingResponse = response }
                else { self.deliver(response) }
                self.onStep?()
            } catch {
                guard let self, !self.closed, self.generation == token else { return }
                self.inFlight = false
                self.fail(error.localizedDescription)
            }
        }
        return true
    }

    private func deliver(_ data: Data) {
        guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let layers = result["layers"] as? [[String: Any]] else {
            fail("Invalid SceneScript output."); return
        }
        let created = (result["created"] as? [[String: Any]] ?? []).prefix(4096), order = result["order"] as? [Int]
        if let meshes = result["meshes"] as? [[String: Any]] { onMeshes?(meshes) }
        if !created.isEmpty || order != nil { onStructure?(Array(created), order) }
        onChanges?(layers)
        if let commands = result["commands"] as? [[String: Any]] { onCommands?(commands) }
        if let camera = result["camera"] as? [String: Any] { onCamera?(camera) }
        if let objects = result["objects"] as? [[String: Any]], !objects.isEmpty { onObjectChanges?(objects) }
        if let scene = result["scene"] as? [String: Any] { onScene?(scene) }
        if let storage = result["storage"] as? [String: [String: String]] { onStorage?(storage) }
        if let errors = result["errors"] as? [[String: Any]], let first = errors.first {
            onDiagnostic?("SceneScript · \(first["layer"] ?? "?") / \(first["property"] ?? "?"): \(first["message"] ?? "Error")")
        }
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        if !value, let pendingResponse {
            self.pendingResponse = nil
            deliver(pendingResponse)
        }
    }

    private func fail(_ message: String) {
        onDiagnostic?(message)
        close()
        onStep?()
    }

    func close() {
        closed = true
        generation += 1
        pendingResponse = nil
        process.close()
    }
}
