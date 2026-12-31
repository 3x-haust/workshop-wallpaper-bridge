import IOSurface
import XCTest
@testable import WorkshopWallpaperBridgeApp
import WorkshopWallpaperCore

/// Small scenes with shaders written for these tests, drawn offscreen and read back.
class SceneEngineTestCase: XCTestCase {
    private(set) var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "scene-engine-\(UUID().uuidString)")
        for folder in ["project", "assets/shaders", "assets/materials/util", "assets/models/util"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        // Windows line ends, as in the original files.
        func shader(_ name: String, _ text: String) throws {
            try text.replacingOccurrences(of: "\n", with: "\r\n").write(to: root.appending(path: "assets/shaders/\(name)"), atomically: true, encoding: .utf8)
        }
        let placed = """
        #include "shared.h"
        uniform mat4 g_ModelViewProjectionMatrix;
        attribute vec3 a_Position;
        attribute vec2 a_TexCoord;
        varying vec2 v_TexCoord;
        varying vec3 v_Screen;
        void main() { gl_Position = place(a_Position, g_ModelViewProjectionMatrix); v_TexCoord = a_TexCoord; v_Screen = gl_Position.xyw; }
        """
        try shader("shared.h", "vec4 place(vec3 position, mat4 matrix) { return mul(vec4(position, 1.0), matrix); }")
        try shader("genericimage2.vert", placed)
        try shader("genericimage2.frag", """
        uniform sampler2D g_Texture0; // {"hidden":true}
        #if BLENDMODE
        uniform sampler2D g_Texture4; // {"hidden":true,"default":"_rt_FullFrameBuffer"}
        #endif
        uniform vec4 g_Color4;
        varying vec2 v_TexCoord;
        varying vec3 v_Screen;
        void main() {
            gl_FragColor = texSample2D(g_Texture0, v_TexCoord) * g_Color4;
        #if BLENDMODE
            gl_FragColor.rgb += texSample2D(g_Texture4, v_Screen.xy / v_Screen.z * 0.5 + 0.5).rgb;
        #endif
        }
        """)
        try shader("flat.vert", placed)
        try shader("flat.frag", "uniform vec3 g_Color;\nuniform float g_Alpha;\nvoid main() { gl_FragColor = vec4(g_Color, g_Alpha); }")
        try shader("composelayer.vert", """
        uniform mat4 g_ModelViewProjectionMatrix;
        attribute vec3 a_Position;
        attribute vec2 a_TexCoord;
        varying vec3 v_Screen;
        void main() { v_Screen = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix).xyw; gl_Position = vec4(a_TexCoord * 2.0 - 1.0, 0.0, 1.0); }
        """)
        try shader("composelayer.frag", "varying vec3 v_Screen;\nuniform sampler2D g_Texture0; // {\"hidden\":true}\nvoid main() { gl_FragColor = texSample2D(g_Texture0, v_Screen.xy / v_Screen.z * 0.5 + 0.5); }")
        try shader("tint.vert", placed)
        // max(0, vec3) and the mask's switch only work when the engine fills the gaps between both shader languages.
        try shader("tint.frag", """
        // [COMBO] {"material":"mode","combo":"MODE","default":0}
        uniform sampler2D g_Texture0; // {"hidden":true}
        uniform sampler2D g_Texture1; // {"combo":"MASK","default":"util/white"}
        uniform float g_Amount; // {"material":"amount","default":0.25}
        varying vec2 v_TexCoord;
        void main() {
            vec4 color = texSample2D(g_Texture0, v_TexCoord);
        #if MASK
            color.rgb = CAST3(0.0);
        #elif MODE == 1
            color.rgb = max(0, CAST3(1.0) - color.rgb);
        #else
            color.r = g_Amount;
        #endif
            gl_FragColor = color;
        }
        """)
        try json(["material": "materials/util/solidlayer.json", "solidlayer": true], "assets/models/util/solidlayer.json")
        try json(["passes": [["shader": "flat", "blending": "translucent"]]], "assets/materials/util/solidlayer.json")
        try json(["material": "materials/util/composelayer.json", "passthrough": true], "assets/models/util/composelayer.json")
        try json(["passes": [["shader": "composelayer", "blending": "translucent"]]], "assets/materials/util/composelayer.json")
        try json(["passes": [["shader": "tint"]]], "assets/materials/tint.json")
        try json(["passes": [["material": "materials/tint.json"]]], "assets/effect.json")
        try shader("own.vert", placed)
        try shader("own.frag", """
        uniform sampler2D g_Texture0; // {"hidden":true}
        uniform float g_UserAlpha; // {"material":"alpha","default":1.0}
        uniform vec2 g_TexelSize;
        uniform vec4 g_Texture0Resolution;
        void main() { gl_FragColor = vec4(g_UserAlpha, g_TexelSize.x * 40.0, g_Texture0Resolution.x / 100.0, 1.0); }
        """)
        try json(["passes": [["shader": "own"]]], "assets/materials/own.json")
        try json(["passes": [["material": "materials/own.json"]]], "assets/own.json")
        try shader("lend.vert", placed)
        try shader("lend.frag", """
        uniform sampler2D g_Texture0; // {"hidden":true}
        uniform sampler2D g_Texture1; // {"default":"util/white"}
        varying vec2 v_TexCoord;
        void main() { gl_FragColor = texSample2D(g_Texture1, v_TexCoord); }
        """)
        try json(["passes": [["shader": "lend"]]], "assets/materials/lend.json")
        try json(["passes": [["material": "materials/lend.json"]]], "assets/lend.json")
        try json(["material": "materials/quarters.json"], "assets/models/quarters.json")
        try json(["passes": [["shader": "genericimage2", "blending": "translucent", "textures": ["quarters"]]]], "assets/materials/quarters.json")
        try texture(2, 2, [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255]).write(to: root.appending(path: "assets/materials/quarters.tex"))
        try texture(1, 1, [255, 255, 255, 255]).write(to: root.appending(path: "assets/materials/util/white.tex"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func json(_ value: Any, _ path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: value).write(to: url)
    }

    func number(_ value: Int) -> Data { withUnsafeBytes(of: Int32(value).littleEndian) { Data($0) } }

    func texture(_ width: Int, _ height: Int, _ pixels: [UInt8], flags: Int = 3) -> Data {
        var data = Data("TEXV0005\0TEXI0001\0".utf8)
        // Format 0, no smoothing and no repetition.
        for value in [0, flags, width, height, width, height, 0] { data += number(value) }
        data += Data("TEXB0001\0".utf8)
        for value in [1, 1, width, height, pixels.count] { data += number(value) }
        return data + Data(pixels)
    }

    func package(_ objects: [[String: Any]], general: [String: Any] = [:]) throws -> Data {
        let scene = try JSONSerialization.data(withJSONObject: [
            "general": ["orthogonalprojection": ["width": 200, "height": 100], "clearcolor": "0.2 0.2 0.2"].merging(general) { $1 }, "objects": objects
        ] as [String: Any])
        var data = number(8) + Data("PKGV0001".utf8) + number(1)
        data += number("scene.json".utf8.count) + Data("scene.json".utf8) + number(0) + number(scene.count)
        return data + scene
    }

    func engine(_ objects: [[String: Any]], properties: [String: Any] = [:], general: [String: Any] = [:]) throws -> SceneEngine {
        let url = root.appending(path: "project/\(UUID().uuidString).pkg")
        try package(objects, general: general).write(to: url)
        return try SceneEngine(sceneURL: url, assetsDirectory: root.appending(path: "assets"), properties: properties, maximumSize: CGSize(width: 200, height: 100), seed: 0)
    }

    /// Reads colors by position from the top left.
    func draw(_ engine: SceneEngine, _ change: (inout SceneEngineFrame) -> Void = { _ in }) throws -> (Int, Int) -> [Int] {
        var frame = SceneEngineFrame()
        change(&frame)
        let surface = try XCTUnwrap(IOSurface(properties: [.width: engine.width, .height: engine.height, .bytesPerElement: 4, .pixelFormat: 0x42475241]))
        try engine.draw(frame, into: surface)
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let row = surface.bytesPerRow, bytes = Data(bytes: surface.baseAddress, count: row * surface.height)
        return { x, y in [2, 1, 0].map { Int(bytes[y * row + x * 4 + $0]) } }
    }
}
