import AppKit
import XCTest
import simd
@testable import WorkshopWallpaperBridgeApp

/// Scripts and pictures together: what a script does must be seen, and what is seen must reach the script.
final class SceneEngineScriptTests: SceneEngineTestCase {
    /// One scene with its scripts running beside it.
    private final class Stage {
        let engine: SceneEngine, runtime: SceneScriptWorkerRuntime
        var frame = SceneEngineFrame(), errors: [String] = [], late: [[String: Any]] = [], storage: [String: [String: String]] = [:], commands: [[String: Any]] = []
        private var configuration: [String: Any]?

        init(_ engine: SceneEngine, storage: [String: [String: String]] = [:]) throws {
            self.engine = engine
            runtime = try SceneScriptWorkerRuntime()
            configuration = try XCTUnwrap(engine.scriptConfiguration)
            configuration?["storage"] = storage
        }

        func step(_ time: Double, _ more: [String: Any] = [:], changes: [String: Any] = [:]) throws {
            let delta = max(0, time - frame.time)
            var request: [String: Any] = ["frame": ["time": time, "frameTime": delta, "live": engine.liveValues()].merging(more) { $1 }]
            if let configuration { request["configure"] = configuration }
            request.merge(changes) { $1 }
            if !late.isEmpty { request["append"] = late; late = [] }
            configuration = nil
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: runtime.respond(to: JSONSerialization.data(withJSONObject: request))) as? [String: Any])
            errors += (result["errors"] as? [Any] ?? []).map { "\($0)" }
            frame.merge(layers: result["layers"] as? [[String: Any]] ?? [])
            frame.merge(objects: result["objects"] as? [[String: Any]] ?? [])
            frame.merge(meshes: result["meshes"] as? [[String: Any]] ?? [])
            frame.scene.merge(result["scene"] as? [String: Any] ?? [:]) { $1 }
            commands = result["commands"] as? [[String: Any]] ?? []
            frame.commands += commands
            frame.created += result["created"] as? [[String: Any]] ?? []
            if let order = result["order"] as? [Int] { frame.order = order }
            if let camera = result["camera"] as? [String: Any] { frame.camera = camera }
            storage.merge(result["storage"] as? [String: [String: String]] ?? [:]) { $1 }
            frame.time = time; frame.delta = delta
        }

        /// Gives the scene and its scripts other settings with the next step.
        func change(_ properties: [String: Any]) throws -> [String: Any] {
            let changes = try XCTUnwrap(engine.change(properties), "The scene would have to be loaded again")
            return ["changed": changes["changed"] as Any, "rebased": changes["rebased"] as Any]
        }
    }

    private func solid(_ id: Int, _ size: String, at origin: String, _ color: Any, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "name": "L\(id)", "image": "models/util/solidlayer.json", "size": size, "origin": origin, "color": color].merging(more) { $1 }
    }
    private func script(_ value: Any, _ source: String) -> [String: Any] { ["value": value, "script": source] }
    private func show(_ stage: Stage, _ time: Double, _ more: [String: Any] = [:], changes: [String: Any] = [:]) throws -> (Int, Int) -> [Int] {
        try stage.step(time, more, changes: changes)
        let pixel = try draw(stage.engine) { $0 = stage.frame }
        stage.late += stage.engine.takeLateScripts()
        XCTAssertEqual(stage.errors, [])
        return pixel
    }
    private let ground = [51, 51, 51], red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255]

    func testLayersFollowTheParentAScriptGivesThem() throws {
        let stage = try Stage(engine([
            solid(1, "20 20", at: "50 50 0", "1 0 0"),
            solid(2, "10 10", at: "50 0 0", "0 1 0", ["visible": script(true, """
            export function init() { thisLayer.setParent(thisScene.getLayer('L1')); }
            export function update() { if (engine.runtime > 1) thisLayer.setParent(null); }
            """)])
        ]))
        var pixel = try show(stage, 0)
        XCTAssertEqual(pixel(100, 50), green); XCTAssertEqual(pixel(50, 95), ground)
        pixel = try show(stage, 2)
        XCTAssertEqual(pixel(50, 97), green); XCTAssertEqual(pixel(100, 50), ground)
    }

    func testMaterialsAndEffectsCanBeChangedAndSwitched() throws {
        let stage = try Stage(engine([
            solid(1, "200 100", at: "100 50 0", "1 1 1", ["effects": [["id": 5, "file": "effect.json", "name": "Tint", "passes": [["constantshadervalues": ["amount": 0.5]]]]],
                "alpha": script(1, """
                let effect;
                export function init() { effect = thisLayer.getEffect('Tint'); }
                export function update(value) {
                    if (engine.runtime > 2) effect.visible = false;
                    else if (engine.runtime > 1) effect.getMaterial(0).amount = 0;
                    return value;
                }
                """)])
        ]))
        XCTAssertEqual(try show(stage, 0)(100, 50), [128, 255, 255])
        XCTAssertEqual(try show(stage, 1.5)(100, 50), [0, 255, 255])
        XCTAssertEqual(try show(stage, 3)(100, 50), [255, 255, 255])
    }

    func testScriptsChangeTheSceneItself() throws {
        let source = "export function update() { if (engine.runtime > 1) thisScene.clearcolor = new Vec3(0, 0, 1); }"
        let stage = try Stage(engine([solid(1, "10 10", at: "20 50 0", "1 0 0", ["visible": script(true, source)])]))
        XCTAssertEqual(try show(stage, 0)(150, 50), ground)
        XCTAssertEqual(try show(stage, 2)(150, 50), blue)
    }

    func testAFlatCameraMovesAndComesCloser() throws {
        let source = """
        export function update() {
            if (engine.runtime < 1) return;
            const camera = thisScene.getCameraTransforms();
            camera.zoom = 2; thisScene.setCameraTransforms(camera);
        }
        """
        let stage = try Stage(engine([solid(1, "20 20", at: "100 50 0", "1 0 0", ["visible": script(true, source)])]))
        XCTAssertEqual(try show(stage, 0)(116, 50), ground)
        let pixel = try show(stage, 2)
        XCTAssertEqual(pixel(116, 50), red); XCTAssertEqual(pixel(124, 50), ground)
    }

    func testShapesThatScriptsBuildAreDrawn() throws {
        let source = """
        let shape;
        export function init() {
            shape = thisScene.createModelData({shapes: [{material: 'materials/red.json', vertexFormat: ['position'],
                vertexBuffer: new Float32Array([0,0,0, 40,0,0, 40,40,0, 0,40,0]), indexBuffer: new Uint32Array([0,1,2, 0,2,3])}]});
            const layer = thisScene.createLayer(shape); layer.origin = new Vec3(100, 20, 0);
        }
        """
        try json(["passes": [["shader": "flat", "constantshadervalues": [:] as [String: Any]]]], "assets/materials/red.json")
        let stage = try Stage(engine([solid(1, "10 10", at: "20 50 0", "0 1 0", ["visible": script(true, source)])]))
        let pixel = try show(stage, 0)
        XCTAssertEqual(stage.engine.issues, [])
        XCTAssertNotEqual(pixel(120, 60), ground); XCTAssertEqual(pixel(120, 30), ground); XCTAssertEqual(pixel(20, 50), green)
    }

    func testAnimationsAreLedByTheirScripts() throws {
        let origin: [String: Any] = ["value": "20 50 0", "animation": ["options": ["fps": 10, "length": 10, "mode": "single", "startpaused": true, "name": "move"],
                                     "c0": [["frame": 0, "value": 20], ["frame": 10, "value": 120]], "c1": [["frame": 0, "value": 50]], "c2": [["frame": 0, "value": 0]]] as [String: Any],
                                     "script": "export function update() { if (engine.runtime > 1 && !shared.on) { shared.on = true; thisLayer.getAnimation('move').play(); } }"]
        let stage = try Stage(engine([solid(1, "10 10", at: "0 0 0", "1 0 0", ["origin": origin])]))
        XCTAssertEqual(try show(stage, 0)(20, 50), red); XCTAssertEqual(try show(stage, 0.9)(20, 50), red)
        _ = try show(stage, 1.5)
        let pixel = try show(stage, 2.6)
        XCTAssertEqual(pixel(120, 50), red); XCTAssertEqual(pixel(20, 50), ground)
    }

    func testWhatScriptsKeepIsThereAtTheNextStart() throws {
        let source = "export function init(value) { const n = (localStorage.get('n') ?? 0) + 1; localStorage.set('n', n); return n > 1 ? new Vec3(0, 1, 0) : value; }"
        func stage(_ storage: [String: [String: String]]) throws -> Stage { try Stage(engine([solid(1, "200 100", at: "100 50 0", script("1 0 0", source))]), storage: storage) }
        let first = try stage([:])
        XCTAssertEqual(try show(first, 0)(50, 50), red)
        let folder = root.appending(path: "kept"), display = UUID()
        SceneScriptStorage(project: root, display: display, root: folder).save(first.storage)
        XCTAssertEqual(try show(stage(SceneScriptStorage(project: root, display: display, root: folder).load()), 0)(50, 50), green)
        XCTAssertNil(SceneScriptStorage(project: root, display: UUID(), root: folder).load()["screen"], "Every display keeps its own")
    }

    func testCreatedLayersKnowTheirSizeAtOnceAndGoWithTheirScript() throws {
        let source = """
        let made;
        export function init() { made = thisScene.createLayer('models/dot.json'); made.origin = new Vec3(made.size.x * 10, 50, 0); made.scale = new Vec3(10, 10, 1); }
        export function update() { if (engine.runtime > 1 && made) { thisScene.destroyLayer(made); made = null; } }
        """
        try texture(2, 2, [UInt8](repeating: 255, count: 16)).write(to: root.appending(path: "assets/materials/dot.tex"))
        try json(["passes": [["shader": "genericimage2", "textures": ["dot"]]]], "assets/materials/dot.json")
        try json(["material": "materials/dot.json", "autosize": true], "assets/models/dot.json")
        let stage = try Stage(engine([solid(1, "10 10", at: "150 50 0", "0 0 1", ["visible": script(true, source)])]))
        XCTAssertEqual(try show(stage, 0)(20, 50), [255, 255, 255])
        XCTAssertEqual(try show(stage, 2)(20, 50), ground)
    }

    func testChangedSettingsAreSeenAtOnceWithoutLoadingAgain() throws {
        let user: (String, Any) -> [String: Any] = { ["user": $0, "value": $1] }
        let first: [String: Any] = ["tone": "1 0 0", "box": true, "strong": 0.5, "shine": true, "size": "20 20"]
        let engine = try engine([
            solid(1, "100 100", at: "50 50 0", user("tone", "1 1 1")),
            solid(2, "20 20", at: "50 50 0", "0 0 1", ["visible": user("box", true)]),
            solid(3, "100 100", at: "150 50 0", "1 1 1", ["effects": [["id": 5, "file": "effect.json", "visible": user("shine", true), "passes": [["constantshadervalues": ["amount": user("strong", 1)]]]]]])
        ], properties: first)
        var pixel = try draw(engine)
        XCTAssertEqual(pixel(10, 50), red); XCTAssertEqual(pixel(50, 50), blue); XCTAssertEqual(pixel(150, 50), [128, 255, 255])
        XCTAssertNotNil(engine.change(first.merging(["tone": "0 1 0", "box": false, "strong": 0.0]) { $1 }))
        pixel = try draw(engine)
        XCTAssertEqual(pixel(10, 50), green); XCTAssertEqual(pixel(50, 50), green); XCTAssertEqual(pixel(150, 50), [0, 255, 255])
        XCTAssertNotNil(engine.change(first.merging(["shine": false]) { $1 }))
        pixel = try draw(engine)
        XCTAssertEqual(pixel(50, 50), blue); XCTAssertEqual(pixel(150, 50), [255, 255, 255])
    }

    func testAHiddenLayerThatWasNeverLoadedNeedsTheSceneAgain() throws {
        let engine = try engine([solid(1, "20 20", at: "50 50 0", "1 0 0", ["visible": ["user": "box", "value": false] as [String: Any]])], properties: ["box": false, "other": 1])
        XCTAssertNotNil(engine.change(["box": false, "other": 2])); XCTAssertNil(engine.change(["box": true, "other": 2]))
    }

    func testScriptsHearOfChangedSettingsAndSeeTheirValues() throws {
        let source = """
        export var scriptProperties = createScriptProperties().addSlider({name: 'shift', value: 0}).finish();
        let heard = 0;
        export function applyUserProperties(changed) { if (changed.tone) heard++; }
        export function update(value) { value.x = scriptProperties.shift + heard * 10 + (thisLayer.color.y > 0.5 ? 100 : 0); return value; }
        """
        let place: [String: Any] = ["value": "0 50 0", "script": source, "scriptproperties": ["shift": ["user": "shift", "value": 20]]]
        let stage = try Stage(engine([solid(1, "10 10", at: "0 0 0", ["user": "tone", "value": "1 0 0"], ["origin": place])], properties: ["tone": "1 0 0", "shift": 20]))
        _ = try show(stage, 0)
        XCTAssertEqual(try show(stage, 0.1)(30, 50), red, "At the start a script hears of all settings once")
        let changes = try stage.change(["tone": "0 1 0", "shift": 40])
        XCTAssertEqual(try show(stage, 0.2, changes: changes)(160, 50), green)
    }

    func testTextsFollowTheirSettings() throws {
        let engine = try engine([["id": 1, "name": "T", "text": ["user": "words", "value": ""] as [String: Any], "pointsize": ["user": "big", "value": 10] as [String: Any], "origin": "100 50 0", "color": "1 1 1"]],
                                properties: ["words": "I", "big": 5])
        func ink() throws -> Int { let pixel = try draw(engine); return (0..<200).reduce(0) { sum, x in sum + (0..<100).filter { pixel(x, $0)[0] > 120 }.count } }
        let small = try ink()
        XCTAssertGreaterThan(small, 0)
        XCTAssertNotNil(engine.change(["words": "WWW", "big": 5]))
        let wide = try ink()
        XCTAssertGreaterThan(wide, small * 2)
        XCTAssertNotNil(engine.change(["words": "WWW", "big": 10]))
        XCTAssertGreaterThan(try ink(), wide * 2)
    }

    func testMaterialsTakePicturesAndColorsTheUserChose() throws {
        try json(["passes": [["shader": "genericimage2", "textures": ["quarters"], "usertextures": [["name": "photo"]]]]], "assets/materials/chosen.json")
        try json(["material": "materials/chosen.json"], "assets/models/chosen.json")
        try json(["passes": [["shader": "tint", "usershadervalues": ["strong": "amount"]]]], "assets/materials/older.json")
        try json(["passes": [["material": "materials/older.json"]]], "assets/older.json")
        let space = CGColorSpaceCreateDeviceRGB(), context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: space, components: [0, 1, 0, 1])!); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let file = root.appending(path: "photo.png")
        try XCTUnwrap(NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])).write(to: file)
        let objects: [[String: Any]] = [
            ["id": 1, "image": "models/chosen.json", "size": "100 100", "origin": "50 50 0"],
            solid(2, "100 100", at: "150 50 0", "1 1 1", ["effects": [["id": 5, "file": "older.json"]]])
        ]
        let plain = try engine(objects, properties: ["photo": "", "strong": 0.0]), pixel = try draw(plain)
        XCTAssertEqual(pixel(25, 25), red); XCTAssertEqual(pixel(150, 50), [0, 255, 255])
        XCTAssertNil(plain.change(["photo": file.path, "strong": 0.0]))
        XCTAssertNotNil(plain.change(["photo": "", "strong": 1.0])); XCTAssertEqual(try draw(plain)(150, 50), [255, 255, 255])
        XCTAssertEqual(try draw(engine(objects, properties: ["photo": file.path, "strong": 0.0]))(25, 25), green)
    }
}
