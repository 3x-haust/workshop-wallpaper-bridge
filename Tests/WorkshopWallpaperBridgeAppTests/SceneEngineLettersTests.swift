import CoreText
import XCTest
@testable import WorkshopWallpaperBridgeApp

final class SceneEngineLettersTests: SceneEngineTestCase {
    private func letter(_ text: String, _ size: CGFloat) -> (font: CTFont, glyph: CGGlyph) {
        let font = CTFontCreateWithName("Arial" as CFString, size, nil)
        var character = Array(text.utf16), glyph = CGGlyph()
        CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        return (font, glyph)
    }

    func testStraightLettersStandOnWholeDots() throws {
        let (font, glyph) = letter("I", 58), face = try XCTUnwrap(SceneEngineLetterFace.of(font))
        let drawn = try XCTUnwrap(face.glyph(glyph, points: 14, isOutline: false))
        XCTAssertEqual(drawn.bottom, 0)
        // Hints put its top and foot on whole dots, and leave its sides where they are.
        let rows = stride(from: 0, to: drawn.cover.count, by: drawn.width).map { Array(drawn.cover[$0..<$0 + drawn.width]) }
        XCTAssertEqual(Set(rows).count, 1); XCTAssertTrue(drawn.cover.contains(255))
        let outline = try XCTUnwrap(face.glyph(glyph, points: 14, isOutline: true))
        XCTAssertEqual([outline.left, outline.bottom, outline.width, outline.height], [drawn.left, drawn.bottom, drawn.width, drawn.height])
        XCTAssertFalse(outline.steps.isEmpty)
    }

    func testDistancesGrowTowardsTheMiddleOfALetter() throws {
        let square: [Double] = [0, 0, 0, 1, 0, 32, 1, 32, 32, 1, 32, 0, 1, 0, 0]
        let field = try XCTUnwrap(SceneEngineLetterSheet.field(square, left: 0, bottom: 0, width: 32, height: 32, size: 32))
        XCTAssertEqual([field.width, field.height], [56, 56])
        func middle(_ x: Int) -> UInt8 { Array(field.dots[(28 * 56 + x) * 3..<(28 * 56 + x) * 3 + 3]).sorted()[1] }
        XCTAssertLessThan(middle(6), middle(11)); XCTAssertLessThan(middle(11), 128); XCTAssertGreaterThan(middle(12), 127); XCTAssertGreaterThan(middle(28), 250)
    }

    func testLettersInASheetNeverTouch() throws {
        let sheet = SceneEngineLetterSheet(.cover)
        sheet.add(Dictionary(uniqueKeysWithValues: (1...60).map { size in ("\(size)", { (size, 61 - size, [UInt8](repeating: 255, count: size * (61 - size))) }) }))
        let cells = try (1...60).map { try XCTUnwrap(sheet.cell("\($0)")) }, version = sheet.version
        for (index, cell) in cells.enumerated() {
            XCTAssertGreaterThan(min(cell.x, cell.y), 0)
            XCTAssertLessThan(cell.x + cell.width, sheet.width); XCTAssertLessThan(cell.y + cell.height, sheet.height)
            for other in cells.dropFirst(index + 1) {
                XCTAssertTrue(cell.x + cell.width < other.x || other.x + other.width < cell.x || cell.y + cell.height < other.y || other.y + other.height < cell.y)
            }
        }
        sheet.add(["1": { XCTFail("It is there already"); return nil }])
        XCTAssertEqual(sheet.version, version)
    }

    func testAllSizesOfAFontShareTheirDistances() {
        let shapes = SceneEngineLetterShapes()
        func cell(_ size: Double) -> [Float] {
            let text = SceneEngineText(values: ["pointsize": size, "msdf": true, "padding": 0], shapes: shapes) { _ in nil }
            return Array(text.draw("H").corners[1].prefix(20))
        }
        func part(_ corners: [Float]) -> [Float] { [corners[3], corners[4], corners[18], corners[19]] }
        let small = cell(8), large = cell(23)
        XCTAssertEqual(part(small), part(large)); XCTAssertLessThan(small[5] - small[0], large[5] - large[0])
    }

    func testALongTextIsReadyAtOnce() {
        let text = SceneEngineText(values: ["pointsize": 8]) { _ in nil }, start = Date()
        XCTAssertFalse(text.draw(String(repeating: "Many letters. ", count: 1500)).isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testAGroundAndItsLettersAreEachSeenThrough() throws {
        let text: [String: Any] = ["id": 1, "text": "I", "font": "systemfont_arial", "pointsize": 20, "opaquebackground": true, "backgroundcolor": "1 0 0", "color": "1 1 1", "alpha": 0.5, "origin": "100 50 0"]
        let color = try draw(try engine([text]))
        XCTAssertEqual(color(100, 50)[0], 204, accuracy: 2); XCTAssertEqual(color(100, 50)[1], 140, accuracy: 2)
        XCTAssertEqual(color(75, 50)[0], 153, accuracy: 2); XCTAssertEqual(color(75, 50)[1], 26, accuracy: 2)
    }

    func testAnAddedTextAddsItsGroundToo() throws {
        let text: [String: Any] = ["id": 1, "text": "I", "font": "systemfont_arial", "pointsize": 20, "opaquebackground": true, "backgroundcolor": "0.4 0 0", "color": "0 0.4 0", "colorBlendMode": 31, "origin": "100 50 0"]
        let color = try draw(try engine([text]))
        XCTAssertEqual(color(100, 50)[0], 153, accuracy: 2); XCTAssertEqual(color(100, 50)[1], 153, accuracy: 2)
        XCTAssertEqual(color(75, 50)[0], 153, accuracy: 2); XCTAssertEqual(color(75, 50)[1], 51, accuracy: 2)
    }

    func testLettersOnAPathKeepTheirColor() throws {
        let shaders = root.appending(path: "assets/shaders")
        for (name, kind) in [("genericimage4", "vert"), ("genericimage4", "frag")] {
            try FileManager.default.copyItem(at: shaders.appending(path: "genericimage2.\(kind)"), to: shaders.appending(path: "\(name).\(kind)"))
        }
        try Data("""
        attribute vec3 a_Position;
        attribute vec2 a_TexCoord;
        varying vec2 v_TexCoord;
        void main() { gl_Position = vec4(a_Position, 1.0); v_TexCoord = a_TexCoord; }
        """.utf8).write(to: shaders.appending(path: "passthrough.vert"))
        try Data("""
        varying vec2 v_TexCoord;
        uniform sampler2D g_Texture0;
        uniform vec4 g_Color4;
        void main() {
            vec4 color = texSample2D(g_Texture0, v_TexCoord);
        #if UNPREMULTIPLY
            color = vec4(color.rgb / max(color.a, 0.000001), color.a * g_Color4.a);
        #endif
            gl_FragColor = color;
        }
        """.utf8).write(to: shaders.appending(path: "passthrough.frag"))
        let points: [[String: Any]] = [["id": 1, "mode": 0, "position": "-80 0 0", "incoming": "0 0 0", "outgoing": "0 0 0"], ["id": 2, "mode": 0, "position": "80 0 0", "incoming": "0 0 0", "outgoing": "0 0 0"]]
        let path: [String: Any] = ["id": 9, "name": "path", "origin": "100 50 0", "path": ["closed": false, "points": points]]
        let text: [String: Any] = ["id": 1, "text": "HHH", "font": "systemfont_arial", "pointsize": 14, "color": "1 1 1", "alpha": 0.5, "origin": "0 0 0", "size": "100 100",
                                   "pathdeform": true, "pathdeformsource": 9, "pathdeformmode": 0]
        let color = try draw(try engine([path, text])), all = (0..<200).flatMap { x in (0..<100).map { color(x, $0)[0] } }
        // Half of white over the ground, and nothing darker than the ground at the edges.
        XCTAssertEqual(all.max() ?? 0, 153, accuracy: 2); XCTAssertEqual(all.min() ?? 0, 51, accuracy: 1)
    }

    func testAPictureWithEffectsIsReadALittleInsideItsSides() throws {
        try json(["material": "materials/stripes.json"], "assets/models/stripes.json")
        try json(["passes": [["shader": "genericimage2", "blending": "translucent", "textures": ["stripes"]]]], "assets/materials/stripes.json")
        let row: [UInt8] = [0, 0, 0, 255, 0, 255, 0, 255, 0, 0, 0, 255, 0, 255, 0, 255]
        try texture(4, 4, row + row + row + row).write(to: root.appending(path: "assets/materials/stripes.tex"))
        let plain: [String: Any] = ["id": 1, "image": "models/stripes.json", "size": "200 100", "origin": "100 50 0"]
        XCTAssertEqual(try draw(try engine([plain]))(47, 50)[1], 0)
        let color = try draw(try engine([plain.merging(["effects": [["file": "effect.json"]]]) { $1 }]))
        XCTAssertEqual(color(44, 50)[1], 0); XCTAssertEqual(color(47, 50)[1], 255); XCTAssertEqual(color(152, 50)[1], 0); XCTAssertEqual(color(156, 50)[1], 255)
    }

    func testAWordIsNoNumberForAnEffect() throws {
        func red(_ amount: Any) throws -> Int {
            let layer: [String: Any] = ["id": 1, "image": "models/util/solidlayer.json", "size": "200 100", "origin": "100 50 0", "color": "0 1 0",
                                        "effects": [["file": "effect.json", "passes": [["constantshadervalues": ["amount": amount]]]]]]
            return try draw(try engine([layer]))(100, 50)[0]
        }
        XCTAssertEqual(try red(0.8), 204, accuracy: 1); XCTAssertEqual(try red("0.8"), 0)
    }
}
