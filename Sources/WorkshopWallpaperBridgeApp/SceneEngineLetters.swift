import CoreText
import Foundation
import FreeType
import LetterFields

/// Letters with their strokes set on whole rows of pixels, as the hints in their font say. The system's own drawing leaves hints out.
final class SceneEngineLetterFace: @unchecked Sendable {
    /// One letter: how much of each pixel it covers, or its outline. `left` and `bottom` say where its box begins beside the pen.
    struct Glyph { let left: Int, bottom: Int, width: Int, height: Int, cover: [UInt8], steps: [Double] }
    private struct Key: Hashable { let glyph: CGGlyph, size: Int, isOutline: Bool }

    // The library and its faces are not made for more than one thread.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var library: FT_Library?
    nonisolated(unsafe) private static var known: [String: SceneEngineLetterFace?] = [:]

    private let face: FT_Face, data: UnsafeMutableBufferPointer<UInt8>
    private var size = 0, glyphs: [Key: Glyph?] = [:]

    /// Nothing for fonts whose letters are colourful or change their shape, or that say too little about themselves.
    static func of(_ font: CTFont) -> SceneEngineLetterFace? {
        let head = CTFontCopyTable(font, 0x6865_6164, []) as Data?
        let key = "\(CTFontCopyPostScriptName(font))|\(CTFontGetGlyphCount(font))|\(head.map { $0.prefix(36).base64EncodedString() } ?? "")"
        return lock.withLock {
            if let face = known[key] { return face }
            if known.count >= 64 { known = [:] }
            let face = SceneEngineLetterFace(font)
            known[key] = face
            return face
        }
    }

    private init?(_ font: CTFont) {
        if Self.library == nil { FT_Init_FreeType(&Self.library) }
        guard let library = Self.library, let data = Self.file(font) else { return nil }
        var face: FT_Face?
        guard FT_New_Memory_Face(library, data.baseAddress, FT_Long(data.count), 0, &face) == 0, let face else { data.deallocate(); return nil }
        self.face = face; self.data = data
    }

    deinit { FT_Done_Face(face); data.deallocate() }

    /// The font's tables put together to a file again; the letters keep their numbers.
    private static func file(_ font: CTFont) -> UnsafeMutableBufferPointer<UInt8>? {
        // The list holds the names themselves, not objects.
        guard let list = CTFontCopyAvailableTables(font, []) else { return nil }
        let tags = (0..<CFArrayGetCount(list)).map { UInt32(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(list, $0))) }.sorted()
        let colourful: Set<UInt32> = [0x434F_4C52, 0x7362_6978, 0x4342_4454, 0x5356_4720], outlines: Set<UInt32> = [0x676C_7966, 0x4346_4620]
        guard !tags.isEmpty, tags.count <= 128, colourful.isDisjoint(with: tags), !outlines.isDisjoint(with: tags), CTFontCopyVariation(font) == nil else { return nil }
        var tables: [(tag: UInt32, data: Data)] = [], place = 12 + tags.count * 16, total = place
        for tag in tags {
            guard let data = CTFontCopyTable(font, tag, []) as Data? else { continue }
            tables.append((tag, data)); total += (data.count + 3) & ~3
        }
        guard total <= 64 * 1024 * 1024 else { return nil }
        let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: total)
        output.initialize(repeating: 0)
        func write(_ value: UInt32, at place: Int, bytes: Int = 4) { for index in 0..<bytes { output[place + index] = UInt8(truncatingIfNeeded: value >> UInt32((bytes - 1 - index) * 8)) } }
        place = 12 + tables.count * 16
        write(tags.contains(0x4346_4620) ? 0x4F54_544F : 0x0001_0000, at: 0); write(UInt32(tables.count), at: 4, bytes: 2)
        for (index, table) in tables.enumerated() {
            write(table.tag, at: 12 + index * 16); write(UInt32(place), at: 20 + index * 16); write(UInt32(table.data.count), at: 24 + index * 16)
            _ = UnsafeMutableBufferPointer(rebasing: output[place..<place + table.data.count]).update(fromContentsOf: table.data)
            place += (table.data.count + 3) & ~3
        }
        return output
    }

    /// `points` is the size a scene gives its text, for a print of 300 dots an inch.
    func glyph(_ number: CGGlyph, points: Double, isOutline: Bool) -> Glyph? {
        let key = Key(glyph: number, size: Int((points * 64 + 0.01).rounded(.down)), isOutline: isOutline)
        return Self.lock.withLock {
            if let glyph = glyphs[key] { return glyph }
            if glyphs.count >= 1024 { glyphs = [:] }
            let glyph = load(key)
            glyphs[key] = glyph
            return glyph
        }
    }

    private func load(_ key: Key) -> Glyph? {
        if size != key.size { guard FT_Set_Char_Size(face, 0, FT_F26Dot6(key.size), 300, 300) == 0 else { size = 0; return nil }; size = key.size }
        guard FT_Load_Glyph(face, FT_UInt(key.glyph), FT_Int32(key.isOutline ? FT_LOAD_NO_BITMAP : FT_LOAD_RENDER)) == 0, let slot = face.pointee.glyph else { return nil }
        if key.isOutline {
            guard slot.pointee.format == FT_GLYPH_FORMAT_OUTLINE else { return nil }
            var box = FT_BBox(), steps = [Double]()
            FT_Outline_Get_CBox(&slot.pointee.outline, &box)
            withUnsafeMutablePointer(to: &steps) { steps in
                var calls = FT_Outline_Funcs(
                    move_to: { to, context in SceneEngineLetterFace.add(0, [to], context) }, line_to: { to, context in SceneEngineLetterFace.add(1, [to], context) },
                    conic_to: { a, to, context in SceneEngineLetterFace.add(2, [a, to], context) }, cubic_to: { a, b, to, context in SceneEngineLetterFace.add(3, [a, b, to], context) },
                    shift: 0, delta: 0)
                FT_Outline_Decompose(&slot.pointee.outline, &calls, steps)
            }
            let left = Int(box.xMin) >> 6, bottom = Int(box.yMin) >> 6
            return Glyph(left: left, bottom: bottom, width: (Int(box.xMax) + 63) >> 6 - left, height: (Int(box.yMax) + 63) >> 6 - bottom, cover: [], steps: steps)
        }
        let bitmap = slot.pointee.bitmap, width = Int(bitmap.width), height = Int(bitmap.rows), pitch = Int(bitmap.pitch)
        guard bitmap.pixel_mode == UInt8(FT_PIXEL_MODE_GRAY.rawValue) || width == 0 || height == 0, width <= 4096, height <= 4096 else { return nil }
        var cover = [UInt8](repeating: 0, count: width * height)
        if let buffer = bitmap.buffer { for row in 0..<height { for column in 0..<width { cover[row * width + column] = buffer[row * pitch + column] } } }
        return Glyph(left: Int(slot.pointee.bitmap_left), bottom: Int(slot.pointee.bitmap_top) - height, width: width, height: height, cover: cover, steps: [])
    }

    private static func add(_ kind: Double, _ points: [UnsafePointer<FT_Vector>?], _ context: UnsafeMutableRawPointer?) -> Int32 {
        guard let steps = context?.assumingMemoryBound(to: [Double].self) else { return 1 }
        steps.pointee.append(kind)
        for point in points { guard let point = point?.pointee else { return 1 }; steps.pointee += [Double(point.x) / 64, Double(point.y) / 64] }
        return 0
    }
}

/// The distances around the letters of a scene. All sizes of a font share them, as the first one that needed a letter made it.
final class SceneEngineLetterShapes {
    typealias Shape = (width: Int, height: Int, dots: [UInt8])
    private var shapes: [String: Shape] = [:]

    func shape(_ key: String, make: () -> Shape?) -> Shape? {
        if let known = shapes[key] { return known }
        let made = make()
        if shapes.count >= 4096 { shapes = [:] }
        shapes[key] = made
        return made
    }
}

/// The letters of one look side by side in a picture, with an empty line around each.
final class SceneEngineLetterSheet {
    /// How the dots of a letter are to be read.
    enum Kind { case cover, field, colors }
    struct Cell { var x = 0, y = 0; let width: Int, height: Int; fileprivate let dots: [UInt8] }
    static let largest = 8192
    /// Points for the height of a font whose letters are kept as distances, and how far around them those go.
    static let points = 32.0, reach = 12

    let kind: Kind
    private(set) var width = 256, height = 256
    /// Changes with every new letter.
    private(set) var version = 0
    private var cells: [String: Cell] = [:], row = (y: 1, height: 0, x: 1)

    init(_ kind: Kind) { self.kind = kind }

    func cell(_ key: String) -> Cell? { cells[key] }

    /// Puts in all letters that are not there yet; those no longer needed go when there is no room.
    func add(_ wanted: [String: () -> (width: Int, height: Int, dots: [UInt8])?]) {
        var isChanged = false, isFull = false
        for key in wanted.keys.sorted() where cells[key] == nil {
            guard let made = wanted[key]!(), made.width > 0, made.height > 0, made.width + 2 <= Self.largest, made.height + 2 <= Self.largest else { continue }
            var cell = Cell(width: made.width, height: made.height, dots: made.dots)
            if !place(&cell) { isFull = true }
            cells[key] = cell; isChanged = true
        }
        if isFull {
            func area() -> Int { cells.values.reduce(0) { $0 + ($1.width + 1) * ($1.height + 1) } }
            if area() > Self.largest * Self.largest / 4 { cells = cells.filter { wanted[$0.key] != nil } }
            while !arrange(), width < Self.largest || height < Self.largest { if width <= height, width < Self.largest { width *= 2 } else { height *= 2 } }
        }
        if isChanged { version += 1 }
    }

    private func place(_ cell: inout Cell) -> Bool {
        if row.x + cell.width + 1 > width { row = (row.y + row.height + 1, 0, 1) }
        guard cell.width + 2 <= width, row.y + cell.height + 1 <= height else { return false }
        cell.x = row.x; cell.y = row.y
        row.x += cell.width + 1; row.height = max(row.height, cell.height)
        return true
    }

    private func arrange() -> Bool {
        row = (1, 0, 1)
        for key in cells.keys.sorted(by: { (cells[$0]!.height, $0) > (cells[$1]!.height, $1) }) { if !place(&cells[key]!) { return false } }
        return true
    }

    /// The whole picture, four numbers for each dot.
    var dots: [UInt8] {
        var output = [UInt8](repeating: 0, count: width * height * 4)
        let parts = switch kind { case .cover: 1; case .field: 3; case .colors: 4 }
        for cell in cells.values where cell.x + cell.width <= width && cell.y + cell.height <= height {
            for y in 0..<cell.height {
                var from = y * cell.width * parts, to = ((cell.y + y) * width + cell.x) * 4
                for _ in 0..<cell.width {
                    for part in 0..<4 { output[to + part] = parts == 1 ? cell.dots[from] : part < parts ? cell.dots[from + part] : 255 }
                    from += parts; to += 4
                }
            }
        }
        return output
    }

    /// The distances around a letter whose box has whole dots; `size` is the height of its font.
    static func field(_ steps: [Double], left: Int, bottom: Int, width: Int, height: Int, size: Int) -> (width: Int, height: Int, dots: [UInt8])? {
        guard width > 0, height > 0 else { return nil }
        let small = Float(points) / Float(max(1, size))
        let across = max(1, Int(Float(width) * small)), up = max(1, Int(Float(height) * small)), scale = Float(max(across, up)) / Float(max(width, height))
        let wide = across + reach * 2, high = up + reach * 2, edge = Float(reach) / scale
        guard wide <= 4096, high <= 4096 else { return nil }
        var dots = [UInt8](repeating: 0, count: wide * high * 3)
        guard letter_field(steps, Int32(steps.count), Int32(wide), Int32(high), Double(scale), Double(edge - Float(left)), Double(edge - Float(bottom)), Double(Float(reach * 2) / scale), &dots) != 0 else { return nil }
        return (wide, high, dots)
    }
}

/// Draws letters from their sheet. The engine's files bring a shader for it; older ones know nothing of distances and this one takes over.
enum SceneEngineLetterShader {
    static let name = "font"

    static func source(_ file: String, _ resources: SceneEngineResources) -> String? {
        guard file == name + ".vert" || file == name + ".frag", resources.shaderSource(name + ".frag")?.contains("DROP_SHADOW_ENABLED") != true else { return nil }
        return file.hasSuffix(".vert") ? vertex : fragment
    }

    private static let vertex = """
    uniform mat4 g_ModelViewProjectionMatrix;
    attribute vec3 a_Position;
    attribute vec2 a_TexCoord;
    varying vec2 v_TexCoord;
    void main() { gl_Position = mul(vec4(a_Position, 1.0), g_ModelViewProjectionMatrix); v_TexCoord = a_TexCoord; }
    """
    private static let fragment = """
    uniform vec4 g_Color4;
    uniform sampler2D g_Texture0; // {"hidden":true}
    uniform vec4 g_Texture0Resolution;
    uniform vec4 g_RenderVar0;
    uniform vec4 g_RenderVar1;
    uniform vec4 g_RenderVar2;
    uniform vec4 g_RenderVar3;
    varying vec2 v_TexCoord;
    float edge(vec2 place) { vec3 parts = texSample2D(g_Texture0, place).rgb; return max(min(parts.r, parts.g), min(max(parts.r, parts.g), parts.b)) - 0.5; }
    float cover(float distance, float softness) {
    #if BLUR_ENABLED || DROP_SHADOW_ENABLED
        float reach = max(softness, 0.5);
        return smoothstep(-reach, reach, distance);
    #else
        return clamp(distance + 0.5, 0.0, 1.0);
    #endif
    }
    void main() {
    #if MSDF
        vec4 result = vec4(0.0, 0.0, 0.0, 0.0);
    #if SHADOW_ONLY == 0
        float scale = g_RenderVar0.x, rim = g_RenderVar0.y, softness = g_RenderVar0.z;
    #if BLUR_ENABLED == 0
        vec2 across = ddx(v_TexCoord), down = ddy(v_TexCoord), turn = sqrt(across * across + down * down) * g_Texture0Resolution.xy;
        scale = max(g_RenderVar0.x * 0.5 * (1.0 / turn.x + 1.0 / turn.y), 1.0);
        rim *= scale / g_RenderVar0.x;
        softness = 0.0;
    #endif
        float distance = edge(v_TexCoord) * scale, inside = cover(distance, softness);
    #if OUTLINE_ENABLED
        result = vec4(mix(g_RenderVar1.rgb, g_Color4.rgb, inside), cover(distance + rim, softness) * g_Color4.a);
    #else
        result = vec4(g_Color4.rgb, inside * g_Color4.a);
    #endif
    #endif
    #if DROP_SHADOW_ENABLED
        float far = edge(v_TexCoord - vec2(g_RenderVar1.w, g_RenderVar2.w) / g_Texture0Resolution.xy) * g_RenderVar0.x;
    #if OUTLINE_ENABLED
        far += g_RenderVar0.y;
    #endif
        float shade = min(1.0, g_RenderVar3.x * cover(far, g_RenderVar0.w)) * g_Color4.a * (1.0 - result.a);
        float whole = result.a + shade;
        result = vec4((result.rgb * result.a + g_RenderVar2.rgb * shade) / max(whole, 0.000001), whole);
    #endif
        gl_FragColor = result;
    #elif COLORFONT
        vec4 color = texSample2D(g_Texture0, v_TexCoord);
        gl_FragColor = vec4(color.rgb, color.a * g_Color4.a);
    #else
        gl_FragColor = vec4(g_Color4.rgb, texSample2D(g_Texture0, v_TexCoord).r * g_Color4.a);
    #endif
    }
    """
}
