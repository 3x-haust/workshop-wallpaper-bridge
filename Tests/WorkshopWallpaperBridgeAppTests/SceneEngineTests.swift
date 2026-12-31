import AppKit
import AVFoundation
import IOSurface
import XCTest
@testable import WorkshopWallpaperBridgeApp
import WorkshopWallpaperCore

final class SceneEngineTests: SceneEngineTestCase {
    func testPicturesAreWholeUnitsLarge() throws {
        func colors(_ size: String, _ scale: String) throws -> (Int, Int) -> [Int] {
            try draw(engine([["id": 1, "image": "models/util/solidlayer.json", "size": size, "scale": scale, "color": "1 0 0", "origin": "100 50 0"]]))
        }
        XCTAssertEqual(try colors("1 0.7", "50 50 1")(100, 50), [51, 51, 51])
        let small = try colors("1.9 1", "50 50 1")
        XCTAssertEqual(small(100, 50), [255, 0, 0]); XCTAssertEqual(small(135, 50), [51, 51, 51])
    }

    func testPicturesStandUprightAndFollowAnimations() throws {
        let engine = try engine([
            ["id": 1, "image": "models/quarters.json", "size": "40 40", "scale": "1 1 1",
             "origin": ["value": "20 80 0", "animation": ["relative": true, "options": ["fps": 10, "length": 20, "mode": "loop"],
                                                       "c0": [["frame": 0, "value": 0], ["frame": 10, "value": 100]],
                                                       "c1": [["frame": 0, "value": 0]], "c2": [["frame": 0, "value": 0]]] as [String: Any]]]
        ])
        let first = try draw(engine)
        XCTAssertEqual(first(12, 12), [255, 0, 0]); XCTAssertEqual(first(28, 12), [0, 255, 0])
        XCTAssertEqual(first(12, 28), [0, 0, 255]); XCTAssertEqual(first(28, 28), [255, 255, 255])
        XCTAssertEqual(first(120, 12), [51, 51, 51], "The clear color")
        let later = try draw(engine) { $0.time = 1 }
        XCTAssertEqual(later(112, 12), [255, 0, 0])
        XCTAssertEqual(later(12, 12), [51, 51, 51])
    }

    func testEffectsRunOnLayersAndOnEverythingBeneath() throws {
        let tint: (Int, [String: Any]) -> [String: Any] = { ["id": $0, "file": "effect.json", "passes": [$1]] }
        let engine = try engine([
            ["id": 1, "image": "models/quarters.json", "size": "40 40", "origin": "20 80 0", "effects": [tint(5, ["constantshadervalues": ["amount": 0.5]])]],
            ["id": 2, "image": "models/util/composelayer.json", "size": "100 100", "origin": "150 50 0", "effects": [tint(6, ["combos": ["mode": 1]])]],
            ["id": 3, "image": "models/util/solidlayer.json", "size": "20 20", "origin": "60 50 0", "color": "0 1 0", "alpha": 0.5],
            ["id": 4, "image": "models/quarters.json", "size": "20 20", "origin": "80 50 0", "colorBlendMode": 31, "color": "0.2 0.2 0.2"]
        ])
        XCTAssertEqual(engine.issues, [])
        let pixel = try draw(engine)
        XCTAssertEqual(pixel(12, 12), [128, 0, 0]); XCTAssertEqual(pixel(28, 12), [128, 255, 0]); XCTAssertEqual(pixel(12, 28), [128, 0, 255])
        XCTAssertEqual(pixel(150, 50), [204, 204, 204], "The compose layer inverts what lies beneath it")
        XCTAssertEqual(pixel(60, 50)[1], 153); XCTAssertEqual(pixel(60, 50)[0], 25, accuracy: 1)
        XCTAssertEqual(pixel(75, 45), [102, 51, 51], "A blend mode adds to the scene so far")
    }

    func testEffectsKeepTheirOwnOpacityAndMeasureInPixelsOfTheirPicture() throws {
        let own: (Int, Any) -> [String: Any] = { ["id": $0, "file": "own.json", "passes": [["constantshadervalues": ["alpha": $1]]]] }
        let fading: [String: Any] = ["value": 1, "animation": ["options": ["fps": 10, "length": 20], "c0": [["frame": 0, "value": 0], ["frame": 10, "value": 1]]]]
        let engine = try engine([
            ["id": 1, "image": "models/quarters.json", "size": "40 40", "origin": "20 50 0", "effects": [own(5, 0.5)]],
            ["id": 2, "image": "models/quarters.json", "size": "20 20", "origin": "100 50 0", "effects": [own(6, fading)]]
        ])
        let first = try draw(engine)
        for (color, expected) in [(first(20, 50), [128, 51, 5]), (first(100, 50), [0, 51, 5])] {
            for (a, b) in zip(color, expected) { XCTAssertEqual(a, b, accuracy: 1, "\(color)") }
        }
        XCTAssertEqual(try draw(engine) { $0.time = 1 }(100, 50)[0], 255)
    }

    func testNamesOfValuesAreTakenExactly() throws {
        let engine = try engine([["id": 1, "image": "models/quarters.json", "size": "40 40", "origin": "20 50 0",
                                  "effects": [["id": 5, "file": "effect.json", "passes": [["constantshadervalues": ["Amount": 0.9]]]]]]])
        XCTAssertEqual(try draw(engine)(12, 42)[0], 64, "A name that only looks alike changes nothing")
    }

    func testAHiddenLayerLendsItsPicture() throws {
        let engine = try engine([
            ["id": 7, "image": "models/quarters.json", "size": "40 40", "origin": "20 50 0", "visible": false],
            ["id": 1, "image": "models/util/solidlayer.json", "size": "40 40", "origin": "100 50 0", "color": "0 0 0",
             "effects": [["id": 5, "file": "lend.json", "passes": [["textures": [NSNull(), "_rt_imageLayerComposite_7_a"]]]]]]
        ])
        let color = try draw(engine)
        XCTAssertEqual(color(92, 42), [255, 0, 0]); XCTAssertEqual(color(12, 42), [51, 51, 51])
    }

    func testAPictureOfAnotherLayerStandsInForAMissingCover() throws {
        let engine = try engine([
            ["id": 7, "image": "models/quarters.json", "size": "40 40", "origin": "20 50 0", "visible": false],
            ["id": 1, "image": "models/util/solidlayer.json", "size": "40 40", "origin": "100 50 0", "color": "0 0 0",
             "effects": [["id": 5, "file": "lend.json", "passes": [["textures": [NSNull(), "_rt_imageLayerComposite_7_a"], "usertextures": [NSNull(), ["name": "$mediaThumbnail", "type": "system"]]]]]]]
        ])
        XCTAssertEqual(try draw(engine)(92, 42), [255, 0, 0])
        let green = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        green.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1)); green.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        XCTAssertEqual(try draw(engine) { $0.artwork = green.makeImage(); $0.artworkRevision = 1 }(92, 42)[0], 0)
    }

    func testBrightnessOnlyCountsInADeepPicture() throws {
        let solid: [String: Any] = ["id": 1, "image": "models/util/solidlayer.json", "size": "200 100", "origin": "100 50 0", "color": "0.4 0.4 0.4", "brightness": 0.5]
        XCTAssertEqual(try draw(try engine([solid], general: ["hdr": true]))(100, 50), [102, 102, 102])
        for (isDeep, expected) in [(false, 1.0), (true, 0.5)] {
            let system = SceneEngineParticles(settings: ["maxcount": 1, "emitter": [["name": "sphererandom", "instantaneous": 1]], "initializer": [["name": "lifetimerandom", "min": 5, "max": 5]]],
                                              override: ["brightness": 0.5], user: [:], isDeep: isDeep, seed: 1) { _ in nil }
            system.step(0.1, input: .init())
            XCTAssertEqual(system.particles.first?.baseColor.x ?? 0, expected, accuracy: 0.001)
        }
    }

    func testATextHoldsOnToTheEdgeOfTheScreen() throws {
        func label(_ side: String) -> [String: Any] {
            ["id": 1, "text": "", "pointsize": 1, "padding": 9, "opaquebackground": true, "backgroundcolor": "1 0 0", "origin": "185 50 0", "anchor": side]
        }
        for (side, x) in [("none", nil), ("right", 135), ("center", 185)] as [(String, Int?)] {
            var text = label(side); text["text"] = "i"
            let pixel = try draw(try engine([text])) { $0.screen = (200, 200, CGRect(x: 50, y: 0, width: 100, height: 100)) }
            let found = (0..<200).filter { pixel($0, 50)[0] > 200 && pixel($0, 50)[1] < 60 }
            guard let x, x < 150 else { XCTAssertEqual(found, [], side); continue }
            XCTAssertEqual(Double(found.reduce(0, +)) / Double(max(1, found.count)), Double(x - 50) * 2, accuracy: 3, side)
        }
    }

    func testLayersAwayFromTheMiddleRestWhereTheirDepthPutsThem() throws {
        let solid: [String: Any] = ["id": 1, "image": "models/util/solidlayer.json", "size": "20 20", "origin": "150 50 0", "color": "1 0 0", "parallaxDepth": "0.4 0"]
        let color = try draw(try engine([solid], general: ["cameraparallax": true, "cameraparallaxamount": 1, "cameraparallaxmouseinfluence": 0]))
        XCTAssertEqual(color(170, 50), [255, 0, 0]); XCTAssertEqual(color(150, 50), [51, 51, 51])
        XCTAssertEqual(try draw(try engine([solid]))(150, 50), [255, 0, 0])
    }

    func testPropertiesAndScriptValuesDecideWhatShows() throws {
        let objects: [[String: Any]] = [
            ["id": 1, "image": "models/util/solidlayer.json", "size": "200 100", "origin": "100 50 0", "color": ["user": "tone", "value": "1 0 0"]],
            ["id": 2, "image": "models/util/solidlayer.json", "size": "50 50", "origin": "25 25 0", "color": "0 0 1", "visible": ["user": "box", "value": true]],
            ["id": 3, "image": "models/util/solidlayer.json", "size": "10 10", "origin": "150 50 0", "color": "0 1 0",
             "alpha": ["value": 1, "script": "export function update() { return 0; }"]]
        ]
        let engine = try engine(objects, properties: ["tone": "0 0 0", "box": false])
        let pixel = try draw(engine)
        XCTAssertEqual(pixel(10, 90), [0, 0, 0]); XCTAssertEqual(pixel(150, 50), [0, 255, 0])
        let changed = try draw(engine) { $0.layers = [3: ["origin": [20.0, 20.0, 0.0], "angles": [0.0, 0.0, 90.0], "scale": [1.0, 2.0, 1.0]]] }
        XCTAssertEqual(changed(150, 50), [0, 0, 0]); XCTAssertEqual(changed(12, 80), [0, 255, 0], "Script angles are degrees")
        XCTAssertNotNil(engine.scriptConfiguration)
        XCTAssertFalse(engine.usesAudio); XCTAssertFalse(engine.usesMedia)
    }

    func testScriptsCanAddSortAndRemoveLayers() throws {
        let source = """
        let bar;
        export function init() { bar=thisScene.createLayer('models/util/solidlayer.json'); bar.origin=new Vec3(50,50,0); bar.scale=new Vec3(40,40,1);
            bar.color=new Vec3(1,0,0); thisScene.sortLayer(bar, thisScene.getLayerIndex(thisLayer)); }
        export function update() { if(engine.runtime>1)thisScene.destroyLayer(bar); }
        """
        let engine = try engine([
            ["id": 1, "image": "models/util/solidlayer.json", "size": "20 20", "origin": "50 50 0", "color": "0 0 1", "visible": ["value": true, "script": source]]
        ])
        let runtime = try SceneScriptWorkerRuntime()
        var frame = SceneEngineFrame()
        func send(_ time: Double, configure: Bool) throws {
            var request: [String: Any] = ["frame": ["time": time]]
            if configure { request["configure"] = engine.scriptConfiguration }
            let response = try runtime.respond(to: JSONSerialization.data(withJSONObject: request))
            let result = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
            XCTAssertEqual((result["errors"] as? [Any])?.count, 0, "\(result)")
            frame.created += result["created"] as? [[String: Any]] ?? []
            frame.commands += result["commands"] as? [[String: Any]] ?? []
            if let order = result["order"] as? [Int] { frame.order = order }
            for item in result["layers"] as? [[String: Any]] ?? [] {
                if let id = item["id"] as? Int, let values = item["values"] as? [String: Any] { frame.layers[id, default: [:]].merge(values) { $1 } }
            }
        }
        try send(0, configure: true)
        var pixel = try draw(engine) { $0 = frame }
        XCTAssertEqual(pixel(50, 50), [0, 0, 255], "Sorted beneath the layer that made it")
        // A layer without a size is one unit large, so its scale is its size.
        XCTAssertEqual(pixel(65, 50), [255, 0, 0]); XCTAssertEqual(pixel(80, 50), [51, 51, 51])
        try send(2, configure: false)
        pixel = try draw(engine) { $0 = frame }
        XCTAssertEqual(pixel(65, 50), [51, 51, 51])
    }

    func testWhatIsMissingIsLeftOutOfTheRest() throws {
        for lost in [["image": "models/missing.json"], ["model": "models/thing.mdl"], ["image": "../../secret.json"]] as [[String: Any]] {
            let engine = try engine([["id": 1].merging(lost) { $1 }, ["id": 2, "image": "models/util/solidlayer.json", "size": "20 20", "origin": "150 50 0", "color": "1 0 0"]])
            XCTAssertEqual(engine.issues.count, 1, "\(lost)")
            let pixel = try draw(engine)
            XCTAssertEqual(pixel(150, 50), [255, 0, 0]); XCTAssertEqual(pixel(0, 0), [51, 51, 51])
        }
    }

    func testASoundBehindManyLayersIsHeard() throws {
        try Data([1, 2, 3]).write(to: root.appending(path: "assets/last.mp3"))
        let groups: [[String: Any]] = (1...1500).map { ["id": $0, "name": "g\($0)", "origin": "0 0 0"] }
        XCTAssertEqual(try engine(groups + [["id": 1501, "sound": ["last.mp3"]]]).sounds.map(\.id), [1501])
    }

    func testAMaskSwitchesOnOnlyTheChannelsItsPictureHolds() throws {
        let shaders = root.appending(path: "assets/shaders")
        try FileManager.default.copyItem(at: shaders.appending(path: "flat.vert"), to: shaders.appending(path: "masked.vert"))
        try """
        uniform sampler2D g_Texture1; // {"combo":"MASKS","components":[{"combo":"FIRST"},{"combo":"SECOND"},{"combo":"THIRD"},{"combo":"FOURTH"}]}
        void main() {
            vec4 mask = texSample2D(g_Texture1, vec2(0.5, 0.5));
            gl_FragColor = vec4(0.0, 0.0, 0.0, 1.0);
        #if FIRST
            gl_FragColor.r = 1.0;
        #endif
        #if SECOND
            gl_FragColor.g = mask.g;
        #endif
        #if FOURTH
            gl_FragColor.b = 1.0 - mask.a;
        #endif
        }
        """.write(to: shaders.appending(path: "masked.frag"), atomically: true, encoding: .utf8)
        try texture(1, 1, [0, 255, 0, 0], flags: 3 | 1 << 21 | 1 << 23).write(to: root.appending(path: "assets/materials/mask.tex"))
        try json(["passes": [["shader": "masked", "textures": ["util/white", "mask"]]]], "assets/materials/masked.json")
        try json(["material": "materials/masked.json"], "assets/models/masked.json")
        let pixel = try draw(engine([["id": 1, "image": "models/masked.json", "size": "200 100", "origin": "100 50 0"]]))
        XCTAssertEqual(pixel(100, 50), [0, 255, 255])
    }

    func testPublishedShadersThatNoLongerWorkAreReplacedForOldWallpapers() throws {
        try package([]).write(to: root.appending(path: "project/scene.pkg"))
        let root = self.root!, repaired = root.appending(path: "assets/zcompat/scene/shaders/77"), own = root.appending(path: "project/shaders/workshop/77/effects")
        for folder in [repaired, own] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data(#"{"frag": "glow.frag", "maximumprojectid": "1000"}"#.utf8).write(to: repaired.appending(path: "config.json"))
        try Data("new".utf8).write(to: repaired.appending(path: "glow.frag"))
        for name in ["glow.frag", "glow.vert"] { try Data("old".utf8).write(to: own.appending(path: name)) }
        func source(_ project: String, _ name: String) throws -> String? {
            try Data(#"{"workshopid": "\#(project)"}"#.utf8).write(to: root.appending(path: "project/project.json"))
            return try SceneEngineResources(sceneURL: root.appending(path: "project/scene.pkg"), assetsDirectory: root.appending(path: "assets")).shaderSource("workshop/77/effects/" + name)
        }
        XCTAssertEqual(try source("999", "glow.frag"), "new"); XCTAssertEqual(try source("999", "glow.vert"), "old"); XCTAssertEqual(try source("1001", "glow.frag"), "old")
    }

    func testNearParticlesLookLargerOnlyWhenTheirSystemHasDepth() throws {
        func shader(_ name: String, _ text: String) throws { try text.write(to: root.appending(path: "assets/shaders/\(name)"), atomically: true, encoding: .utf8) }
        try shader("speck.vert", """
        uniform mat4 g_ModelViewProjectionMatrix;
        attribute vec3 a_Position;
        attribute vec4 a_TexCoordVec4;
        void main() { gl_Position = mul(vec4(a_Position + vec3((a_TexCoordVec4.xy - 0.5) * 10.0, 0.0), 1.0), g_ModelViewProjectionMatrix); }
        """)
        try shader("speck.frag", "void main() { gl_FragColor = vec4(1.0, 0.0, 0.0, 1.0); }")
        try json(["passes": [["shader": "speck", "blending": "translucent"]]], "assets/materials/speck.json")
        // Halfway to the eye, everything is twice as large and twice as far from the middle.
        let halfway = 25 / tan(47.5 * Double.pi / 180)
        for (flags, middle, outside) in [(4, 140, 120), (0, 120, 140)] {
            try json(["maxcount": 1, "flags": flags, "material": "materials/speck.json", "renderer": [["name": "sprite"]],
                      "emitter": [["name": "sphererandom", "rate": 0, "instantaneous": 1, "distancemax": 0, "origin": "20 0 \(halfway)"]],
                      "initializer": [["name": "lifetimerandom", "min": 100, "max": 100], ["name": "sizerandom", "min": 10, "max": 10]]], "assets/particles/speck\(flags).json")
            let engine = try engine([["id": 1, "particle": "particles/speck\(flags).json", "origin": "100 50 0"]])
            _ = try draw(engine) { $0.delta = 0.1 }
            let pixel = try draw(engine) { $0.time = 0.1; $0.delta = 0.1 }
            XCTAssertEqual(pixel(middle, 50), [255, 0, 0], "\(flags)")
            XCTAssertEqual(pixel(outside, 50), [51, 51, 51], "\(flags)")
            XCTAssertEqual(pixel(middle + 8, 50), flags == 4 ? [255, 0, 0] : [51, 51, 51])
        }
    }

    func testParticlesStayWithinTheirCountAndEndWithTheirLife() {
        let settings: [String: Any] = [
            "maxcount": 5, "emitter": [["name": "sphererandom", "rate": 1000, "distancemax": 0]],
            "initializer": [["name": "lifetimerandom", "min": 1, "max": 1], ["name": "sizerandom", "min": 10, "max": 10],
                            ["name": "velocityrandom", "min": "10 0 0", "max": "10 0 0"]],
            "operator": [["name": "movement"], ["name": "alphafade", "fadeintime": 0.5, "fadeouttime": 1]]
        ]
        let system = SceneEngineParticles(settings: settings, override: ["size": 2.0, "lifetime": 2.0], user: [:], seed: 1) { _ in nil }
        XCTAssertEqual(system.missing, [])
        system.step(0.1, input: .init())
        XCTAssertEqual(system.particles.count, 5)
        for _ in 0..<4 { system.step(0.1, input: .init()) }
        XCTAssertEqual(system.particles[0].size, 10, "Sizes count twice the edge that is drawn")
        XCTAssertEqual(system.particles[0].position.x, 5, accuracy: 0.001, "New ones move in the picture they appear in")
        XCTAssertEqual(system.particles[0].alpha, 0.4, accuracy: 0.001, "They are four steps old")
        let first = system.particles[0].id
        for _ in 0..<20 { system.step(0.1, input: .init()) }
        XCTAssertFalse(system.particles.contains { $0.id == first })
        XCTAssertLessThanOrEqual(system.particles.count, 5)
    }

    @MainActor
    func testLiveViewShowsAPictureEvenWhileCoveredAndReportsFailures() async throws {
        let scene = root.appending(path: "project/scene.pkg"), assets = root.appending(path: "assets"), project = root.appending(path: "project")
        try package([["id": 1, "image": "models/quarters.json", "size": "200 100", "origin": "100 50 0"]]).write(to: scene)
        func view(_ url: URL, failed: @escaping @MainActor (Error) -> Void) -> LiveSceneWallpaperView {
            LiveSceneWallpaperView(frame: CGRect(x: 0, y: 0, width: 100, height: 100), previewURL: nil, displayMode: .fit, audioEnabled: false, audioVolume: 0, load: {
                try await SceneEngineRunner.load(sceneURL: url, assetsDirectory: assets, projectDirectory: project, maximumSize: CGSize(width: 200, height: 100))
            }, failed: failed)
        }
        let shown = view(scene) { XCTFail($0.localizedDescription) }
        shown.setPlaybackSuspended(true)
        try await withCheckedThrowingContinuation { continuation in shown.whenReady { continuation.resume(with: $0) } }
        shown.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(shown.layer?.sublayers?.first { $0.contents is IOSurface })
        XCTAssertEqual(picture.frame, CGRect(x: 0, y: 0, width: 100, height: 100), "The edges beside it are part of what is drawn")
        shown.prepareForClose()

        let failure = expectation(description: "failure")
        let broken = view(root.appending(path: "project/none.pkg")) { _ in failure.fulfill() }
        await fulfillment(of: [failure], timeout: 5)
        broken.prepareForClose()
    }

    /// Six frames of 170.67 pixels share a row of 1024; taken as 170, every sixth would be blank.
    func testFramesOfASheetKeepTheirFractions() {
        let size = 1024.0 / 6
        let frames = (0..<36).map { _ in SceneTextureFrame(imageIndex: 0, duration: 1, x: 0, y: 0, width: size, widthY: 0, heightX: 0, height: size) }
        let cell = SceneTextureAnimation(width: 170, height: 170, frames: frames).cell(inWidth: 1024, height: 1024), width = Float(cell.width)
        for index in 0..<36 {
            let place = Float(index) * width
            XCTAssertEqual(Int(place.rounded(.down)), index / 6)
            XCTAssertEqual(place - place.rounded(.down), Float(index % 6) / 6, accuracy: 0.001)
        }
        XCTAssertEqual(cell.height, 1.0 / 6, accuracy: 0.00001)
        let loose = SceneTextureAnimation(width: 100, height: 64, frames: []).cell(inWidth: 256, height: 64)
        XCTAssertEqual(loose.width, 100.0 / 256, accuracy: 0.00001)
        XCTAssertEqual(loose.height, 1, accuracy: 0.00001)
    }

    /// Placeholders of the author must not flash up, not even in a wallpaper made ready behind another one.
    @MainActor
    func testFirstPictureAlreadyHasWhatTheScriptsSet() async throws {
        let scene = root.appending(path: "project/scene.pkg"), assets = root.appending(path: "assets"), project = root.appending(path: "project")
        try package([["id": 1, "image": "models/util/solidlayer.json", "size": "200 100", "origin": "100 50 0",
                      "color": ["value": "1 0 0", "script": "export function update() { return new Vec3(0, 1, 0); }"]]]).write(to: scene)
        let shown = LiveSceneWallpaperView(frame: CGRect(x: 0, y: 0, width: 200, height: 100), previewURL: nil, displayMode: .fit, audioEnabled: false, audioVolume: 0, load: {
            try await SceneEngineRunner.load(sceneURL: scene, assetsDirectory: assets, projectDirectory: project, maximumSize: CGSize(width: 200, height: 100))
        }, failed: { XCTFail($0.localizedDescription) })
        shown.setPlaybackSuspended(true)
        try await withCheckedThrowingContinuation { continuation in shown.whenReady { continuation.resume(with: $0) } }
        let surface = try XCTUnwrap(shown.layer?.sublayers?.lazy.compactMap { $0.contents as? IOSurface }.first)
        surface.lock(options: .readOnly, seed: nil)
        let pixel = surface.baseAddress.advanced(by: 50 * surface.bytesPerRow + 400).assumingMemoryBound(to: UInt8.self)
        XCTAssertEqual([pixel[0], pixel[1], pixel[2]], [0, 255, 0])
        surface.unlock(options: .readOnly, seed: nil)
        XCTAssertNotNil(IOSurfaceCopyValue(surface, kIOSurfaceColorSpace), "Displays must know which colors these are")
        shown.prepareForClose()
    }

    @MainActor
    func testARunningWallpaperFollowsItsSettingsAndIsLoadedAgainOnlyWhenItMust() async throws {
        let scene = root.appending(path: "project/scene.pkg"), assets = root.appending(path: "assets"), project = root.appending(path: "project")
        try package([["id": 1, "image": "models/util/solidlayer.json", "size": "200 100", "origin": "100 50 0", "color": ["user": "tone", "value": "1 0 0"]],
                     ["id": 2, "image": "models/util/solidlayer.json", "size": "20 20", "origin": "20 20 0", "visible": ["user": "box", "value": false]]]).write(to: scene)
        try json(["general": ["properties": ["tone": ["type": "color", "value": "1 0 0"], "box": ["type": "bool", "value": false]]]], "project/project.json")
        var values: [String: Any] = ["tone": "1 0 0", "box": false], reloads = 0
        let shown = LiveSceneWallpaperView(frame: CGRect(x: 0, y: 0, width: 200, height: 100), previewURL: nil, displayMode: .fit, audioEnabled: false, audioVolume: 0,
                                           settings: { values }, reload: { reloads += 1 }, load: {
            try await SceneEngineRunner.load(sceneURL: scene, assetsDirectory: assets, projectDirectory: project, maximumSize: CGSize(width: 200, height: 100))
        }, failed: { XCTFail($0.localizedDescription) })
        shown.applyAdjustments(WallpaperAdjustments())
        shown.setPlaybackSuspended(true)
        try await withCheckedThrowingContinuation { continuation in shown.whenReady { continuation.resume(with: $0) } }
        func color() -> [UInt8] {
            guard let surface = shown.layer?.sublayers?.lazy.compactMap({ $0.contents as? IOSurface }).first else { return [] }
            surface.lock(options: .readOnly, seed: nil)
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let pixel = surface.baseAddress.advanced(by: 50 * surface.bytesPerRow + 400).assumingMemoryBound(to: UInt8.self)
            return [pixel[2], pixel[1], pixel[0]]
        }
        func wait(_ isDone: () -> Bool) async throws { for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(20)) } }
        XCTAssertEqual(color(), [255, 0, 0])
        var adjustments = WallpaperAdjustments()
        values["tone"] = "0 1 0"; adjustments.properties["tone"] = .string("0 1 0")
        shown.applyAdjustments(adjustments)
        try await wait { color() == [0, 255, 0] }
        XCTAssertEqual(color(), [0, 255, 0]); XCTAssertEqual(reloads, 0)
        values["box"] = true; adjustments.properties["box"] = .bool(true)
        shown.applyAdjustments(adjustments)
        try await wait { reloads > 0 }
        XCTAssertEqual(reloads, 1)
        shown.prepareForClose()
    }

    /// The square crosses the scene in two seconds; the film must end where it begins.
    @MainActor
    func testRecordingRepeatsWithoutAJumpAndLeavesLiveTextOut() async throws {
        let scene = root.appending(path: "project/scene.pkg"), output = root.appending(path: "films/film.mp4")
        try package([
            ["id": 1, "image": "models/util/solidlayer.json", "size": "40 100", "color": "1 1 1",
             "origin": ["value": "20 50 0", "animation": ["relative": true, "options": ["fps": 10, "length": 20, "mode": "single"],
                                                       "c0": [["frame": 0, "value": 0], ["frame": 20, "value": 160]]] as [String: Any]]],
            ["id": 2, "text": ["value": "88:88", "script": "export function update() { return '88:88'; }"], "origin": "100 50 0", "pointsize": 20, "size": "200 100"]
        ]).write(to: scene)
        try await SceneEngineRecorder.record(sceneURL: scene, assetsDirectory: root.appending(path: "assets"),
                                             projectDirectory: root.appending(path: "project"), to: output, seconds: 2, crossfade: 0.2)
        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.05)
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
        func brightness(_ seconds: Double) async throws -> [Double] {
            let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
            let pixels = try SceneEngineTexture.pixels(image)
            return (0..<200).map { Double(pixels.data[(50 * pixels.width + $0) * 4]) }
        }
        let first = try await brightness(0), middle = try await brightness(0.8), last = try await brightness(duration - 0.02)
        func difference(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).map { abs($0 - $1) }.reduce(0, +) / 200 }
        XCTAssertLessThan(difference(first, last), 25)
        XCTAssertGreaterThan(difference(first, middle), 50)
        XCTAssertEqual(first[150], 51, accuracy: 12, "No clock in the film")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.deletingLastPathComponent().path), ["film.mp4"])
    }

    func testAnAutomaticSceneIsAsLargeAsItsPicture() throws {
        try json(["material": "materials/quarters.json", "autosize": true], "assets/models/quarters.json")
        let scene = try engine([["image": "models/quarters.json", "origin": "0 0 0"]], general: ["orthogonalprojection": ["auto": true]])
        let picture = try XCTUnwrap(SceneEngineTexture.size(of: Data(contentsOf: root.appending(path: "assets/materials/quarters.tex"))))
        XCTAssertEqual(scene.canvas, picture)
        let pixel = try draw(scene)
        XCTAssertEqual(pixel(scene.width / 4, scene.height / 4), [255, 0, 0]); XCTAssertNotEqual(pixel(scene.width - 2, scene.height - 2), [51, 51, 51])
    }
}
