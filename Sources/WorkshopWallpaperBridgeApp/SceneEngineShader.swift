import Foundation
import OpenGL.GL3

/// Turns the scene's own shader text into programs for OpenGL 4.1.
/// The text is read from the wallpaper or the user's engine assets when it is needed and never stored.
enum SceneEngineShaderSource {
    struct Metadata {
        let name: String, type: String, material: String, label: String?
        let value: Any?
        let combo: String?
        /// What each channel of the picture switches on, for pictures that hold several masks.
        var channels: [String?] = []
    }

    static func expand(_ text: String, include: (String) -> String?, depth: Int = 0) throws -> String {
        guard depth < 12 else { throw SceneEngineError.shader("Shader includes are nested too deeply.") }
        var output = ""
        // Swift sees "\r\n" as one character, so Windows line ends are changed first.
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#include") {
                let parts = trimmed.components(separatedBy: "\"")
                guard parts.count >= 3, let source = include(parts[1]) else { throw SceneEngineError.shader("Missing shader include.") }
                output += try expand(source, include: include, depth: depth + 1)
            } else if trimmed.hasPrefix("#require") {
                if trimmed.hasSuffix("LightingV1") { output += SceneEngineLighting.source }
            } else {
                output += line + "\n"
            }
            guard output.utf8.count <= 2 * 1024 * 1024 else { throw SceneEngineError.shader("The shader is too large.") }
        }
        return output
    }

    static func metadata(_ source: String) -> [Metadata] {
        matches(#"(?m)^\s*uniform\s+(?:mediump\s+|highp\s+|lowp\s+)?(\w+)\s+(\w+)[^;\n]*;[^\n]*?//\s*(\{[^\n]+\})"#, in: source).compactMap { parts in
            guard let data = parts[3].data(using: .utf8),
                  let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return Metadata(name: parts[2], type: parts[1], material: info["material"] as? String ?? parts[2],
                            label: info["label"] as? String, value: info["default"], combo: info["combo"] as? String,
                            channels: (info["components"] as? [[String: Any]] ?? []).prefix(4).map { $0["combo"] as? String })
        }
    }

    /// Both halves of a shader keep their own numbers, even under the same name; a program here has only one of each.
    static func parted(vertex: String, from fragment: String) -> String {
        let other = Dictionary(metadata(fragment).map { ($0.name, $0) }) { first, _ in first }
        var vertex = vertex
        for item in metadata(vertex) where !item.type.hasPrefix("sampler") {
            guard let twin = other[item.name], twin.type != item.type || twin.material != item.material || "\(twin.value ?? "")" != "\(item.value ?? "")" else { continue }
            vertex = vertex.replacingOccurrences(of: #"\b\#(item.name)\b"#, with: item.name + "_vertex", options: .regularExpression)
        }
        return vertex
    }

    static func defaultCombos(_ source: String) -> [String: Int] {
        var output: [String: Int] = [:]
        for parts in matches(#"\[COMBO\]\s*(\{[^\n]+\})"#, in: source) {
            guard let data = parts[1].data(using: .utf8), let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = info["combo"] as? String else { continue }
            output[name] = info["default"] as? Int ?? 0
        }
        return output
    }

    private static let prefix = """
    #version 410 core
    #define mul(x, y) ((y) * (x))
    #define lerp mix
    #define frac fract
    #define CAST2(x) vec2(x)
    #define CAST3(x) vec3(x)
    #define CAST4(x) vec4(x)
    #define CAST3X3(x) mat3(x)
    #define CASTU(x) uint(x)
    #define CASTI(x) int(x)
    #define CASTF(x) float(x)
    #define DECLARE_SAMPLER2D_PARAMETER(x) sampler2D x
    #define MAKE_SAMPLER2D_ARGUMENT(x) x
    #define clip(x) if ((x) < 0.0) discard
    #define SHADERVERSION 69
    #define HINT_LOOP
    #define saturate(x) clamp(x, 0.0, 1.0)
    #define texSample2D texture
    #define texSample2DLod textureLod
    #define texSample2DCompare(s, uv, depth) vec4(texture(s, vec3(uv, depth)))
    #define sampler2DComparison sampler2DShadow
    #define sampler2DBackBuffer sampler2D
    #define texSample2DBackBuffer(s, uv, size) texture(s, uv)
    #define texLoad2D(s, uv, size) texelFetch(s, ivec2((uv) * vec2(textureSize(s, 0))), 0)
    #define atan2 atan
    #define fmod(x, y) ((x) - (y) * trunc((x) / (y)))
    #define ddx dFdx
    #define ddy dFdy
    #define GLSL 1
    #define sample sample_
    \(mixedSizes)
    """

    /// The engine's language lets a single number stand in for a whole vector in these calls; GLSL does not.
    private static let mixedSizes: String = {
        var text = ""
        for name in ["max", "min", "pow"] {
            text += "float scene_\(name)(float a, float b) { return \(name)(a, b); }\n"
            if name != "pow" { text += "int scene_\(name)(int a, int b) { return \(name)(a, b); }\n" }
            for size in 2...4 {
                let type = "vec\(size)"
                text += "\(type) scene_\(name)(\(type) a, \(type) b) { return \(name)(a, b); }\n"
                text += "\(type) scene_\(name)(\(type) a, float b) { return \(name)(a, \(type)(b)); }\n"
                text += "\(type) scene_\(name)(float a, \(type) b) { return \(name)(\(type)(a), b); }\n"
            }
            text += "#define \(name)(a, b) scene_\(name)(a, b)\n"
        }
        text += "float scene_number(float v) { return v; }\nfloat scene_number(int v) { return float(v); }\nfloat scene_number(uint v) { return float(v); }\nfloat scene_number(bool v) { return v ? 1.0 : 0.0; }\n"
        text += "float scene_same(float to, float v) { return v; }\nint scene_same(int to, float v) { return int(v); }\nuint scene_same(uint to, float v) { return uint(v); }\n"
        text += "float scene_mod(float a, float b) { return a - b * trunc(a / b); }\n"
        let parts = ["", ".x", ".xy", ".xyz", ""]
        for size in 1...4 {
            let type = size == 1 ? "float" : "vec\(size)"
            text += "\(type) scene_fit_\(type)(float a) { return \(type)(a); }\n"
            for given in 2...4 where given >= size { text += "\(type) scene_fit_\(type)(vec\(given) a) { return a\(given == size ? "" : parts[size]); }\n" }
        }
        return text
    }()

    /// Both stages with every switch settled, ready to compile.
    static func stages(vertex: String, fragment: String, combos: [String: Int]) -> (vertex: String, fragment: String) {
        let both = vertex + "\n" + fragment
        let own = Set(matches(#"(?m)^\s*#\s*define\s+(\w+)"#, in: both + "\n" + prefix).map { $0[1] })
        let existence = Set(matches(#"(?m)^\s*#\s*ifn?def\s+(\w+)|defined\s*\(?\s*(\w+)"#, in: both).flatMap { $0.dropFirst() })
        // GLSL does not read an unknown name as zero. Names whose existence is tested must stay unknown,
        // so they become a literal zero where they are read; every other unknown name is defined as zero.
        var defines = combos.filter { name, value in
            name.range(of: #"^[A-Za-z_]\w{0,63}$"#, options: .regularExpression) != nil && (value != 0 || !existence.contains(name))
        }
        var zeros: Set<String> = []
        for line in matches(#"(?m)^\s*#\s*(?:el)?if\s+([^\n]*)"#, in: both) {
            let condition = line[1].components(separatedBy: "//")[0]
            for name in matches(#"\b([A-Za-z_]\w*)\b"#, in: condition).map({ $0[1] })
            where name != "defined" && defines[name] == nil && !own.contains(name) {
                if existence.contains(name) { zeros.insert(name) } else { defines[name] = 0 }
            }
        }
        func settled(_ source: String) -> String {
            let source = balanced(source)
            guard !zeros.isEmpty else { return source }
            return source.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                guard line.range(of: #"^\s*#\s*(el)?if\s"#, options: .regularExpression) != nil else { return String(line) }
                var text = String(line)
                for name in zeros {
                    text = text.replacingOccurrences(of: #"(?<!defined\()(?<!defined )(?<!defined)\b\#(name)\b"#, with: "0", options: .regularExpression)
                }
                return text
            }.joined(separator: "\n")
        }
        // Headers read the pictures before the shader that includes them names them.
        func hoisted(_ source: String) -> String {
            let pattern = #"(?m)^[ \t]*uniform\s+(sampler\w+)\s+(g_Texture\d+)\s*;"#
            var types: [String: String] = [:]
            for parts in matches(pattern, in: source) {
                guard types[parts[2]] ?? parts[1] == parts[1] else { return source }
                types[parts[2]] = parts[1]
            }
            return types.sorted { $0.key < $1.key }.map { "uniform \($0.value) \($0.key);\n" }.joined()
                + source.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        // The engine's language shortens a colour to the size it is put in, cuts numbers to whole ones and takes a number for a condition.
        func converted(_ source: String) -> String {
            var text = upright(source)
            for (type, part) in [("float", ".x"), ("vec2", ".xy"), ("vec3", ".xyz")] {
                text = text.replacingOccurrences(of: #"(\b\#(type)\s+\w+\s*=\s*texSample2D(?:Lod)?(\((?:[^()]|\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))*\)))\s*;"#,
                                                 with: "$1\(part);", options: .regularExpression)
            }
            text = text.replacingOccurrences(of: #"\bint\s+(\w+)\s*=\s*([^;,(){}]+);"#, with: "int $1 = int($2);", options: .regularExpression)
            // The darkness of corners is a picture whose first row is the top, like every other.
            text = text.replacingOccurrences(of: "ClipSpaceToScreenSpace(screenPos)", with: "ClipSpaceToScreenSpace(vec3(screenPos.x, -screenPos.y, screenPos.z))")
            // Ribbons reach to both sides of their line.
            text = text.replacingOccurrences(of: "right * uvs.x * 2.0 - 1.0", with: "right * (uvs.x * 2.0 - 1.0)")
            for name in defines.keys where text.contains(name) {
                text = text.replacingOccurrences(of: #"(?<![=!<>&|][=&|]\s)(?<![<>]\s)(?<![=!<>&|])\b\#(name)\s*\?"#, with: "(\(name) != 0) ?", options: .regularExpression)
            }
            return text
        }
        let header = prefix + defines.sorted { $0.key < $1.key }.map { "#define \($0.key) \($0.value)\n" }.joined()
        return (
            // Shaders expect the first row of every picture to be its top, also of those the graphics card draws. OpenGL draws upwards, so all of it is turned over here.
            header + "#define attribute in\n#define varying out\n#define main scene_main\n" + SceneShaderRenderer.explicitVectorProducts(hoisted(converted(settled(vertex))))
                + "\n#undef main\nvoid main() { scene_main(); gl_Position.y = -gl_Position.y; }\n",
            header + "#define varying in\nout vec4 sceneOutput;\n#define gl_FragColor sceneOutput\n"
                + narrowed(hoisted(converted(settled(fragment))), to: vertex, combos: defines)
        )
    }

    /// The engine overlooks an `#endif` too many or too few.
    private static func balanced(_ source: String) -> String {
        var depth = 0, lines: [Substring] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let word = line.drop { $0 == " " || $0 == "\t" }
            if word.first == "#" {
                let name = word.dropFirst().drop { $0 == " " || $0 == "\t" }
                if name.hasPrefix("if") { depth += 1 } else if name.hasPrefix("endif") || name.hasPrefix("el") {
                    guard depth > 0 else { continue }
                    if name.hasPrefix("endif") { depth -= 1 }
                }
            }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + String(repeating: "\n#endif", count: depth)
    }

    /// Takes the branch for pictures whose first row is the top wherever a shader asks for the language only to know that.
    static func upright(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n")
        for index in lines.indices {
            guard let condition = matches(#"^\s*#\s*(ifdef|ifndef|if)\s+(!?)\s*(HLSL|GLSL)\s*(?://.*)?$"#, in: lines[index]).first else { continue }
            var body: [String] = []
            for line in lines[(index + 1)...] {
                if line.range(of: #"^\s*#"#, options: .regularExpression) != nil { break }
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty, !text.hasPrefix("//") { body.append(text) }
            }
            guard !body.isEmpty, body.allSatisfy({ $0.range(of: #"^\w+\.y\s*=\s*(?:-|1(?:\.0?)?\s*-)\s*\w+\.y\s*;"#, options: .regularExpression) != nil }) else { continue }
            lines[index] = (condition[1] == "ifndef" || condition[2] == "!") == (condition[3] == "HLSL") ? "#if 0" : "#if 1"
        }
        return lines.joined(separator: "\n")
    }

    /// The engine lets a pixel shader read fewer components than the vertex shader wrote; GLSL wants equal types.
    private static func narrowed(_ fragment: String, to vertex: String, combos: [String: Int]) -> String {
        func declarations(_ source: String) -> [String: Set<Int>] {
            var output: [String: Set<Int>] = [:]
            for parts in matches(#"(?m)^\s*varying\s+vec([234])\s+(\w+)\s*;"#, in: source) { output[parts[2], default: []].insert(Int(parts[1])!) }
            return output
        }
        let written = declarations(vertex)
        var result = SceneShaderRenderer.explicitVectorProducts(fragment)
        for (name, sizes) in declarations(fragment) {
            guard sizes.count == 1, let size = sizes.first, let source = written[name], source.count == 1,
                  let full = source.first, full > size else { continue }
            let components = ["", "", ".xy", ".xyz"][size]
            // Every use reads the part it knows; the declaration keeps the name the vertex shader writes.
            result = result.replacingOccurrences(of: #"\b\#(name)\b"#, with: "\(name)_part", options: .regularExpression)
            result = result.replacingOccurrences(of: #"(?m)^\s*varying\s+vec\#(size)\s+\#(name)_part\s*;"#,
                                                 with: "varying vec\(full) \(name);\n#define \(name)_part \(name)\(components)", options: .regularExpression)
        }
        return result
    }

    /// What went wrong, without the driver's remarks.
    static func errors(_ log: String) -> String {
        let lines = log.split(separator: "\n").filter { !$0.hasPrefix("WARNING") }
        return (lines.isEmpty ? log : lines.joined(separator: "\n"))
    }

    /// The source with the lines the driver complained about changed to say what the engine's language leaves unsaid, or nil if nothing helps.
    static func fitted(_ source: String, to log: String) -> String? {
        var lines = source.components(separatedBy: "\n"), changed = false
        for parts in matches(#"ERROR: \d+:(\d+): No matching function for call to (\w+)\("#, in: log) {
            guard let number = Int(parts[1]), lines.indices.contains(number - 1), let next = shortened(lines[number - 1], calling: parts[2], in: source), next != lines[number - 1] else { continue }
            lines[number - 1] = next; changed = true
        }
        for parts in matches(#"ERROR: \d+:(\d+): (Incompatible types in (?:initialization|assignment)|Condition must be|'\?' : |'[-+*/%]' does not operate|Use of undeclared|[^\n]*(?:assign|initial)[^\n]*)"#, in: log) {
            guard let number = Int(parts[1]), lines.indices.contains(number - 1) else { continue }
            let line = lines[number - 1]
            // Several statements in one line: each gets its own, so that the next round names the one that is meant.
            if matches(#"^\s*(?:#|for\b)|//"#, in: line).isEmpty, matches(#";\s*(?:/\*scene_fit\*/)?\s*[^\s/]"#, in: line).isEmpty == false {
                lines[number - 1] = line.replacingOccurrences(of: #";(\s*/\*scene_fit\*/)?"#, with: ";$1\n", options: .regularExpression); changed = true
                continue
            }
            guard !line.contains("scene_fit") else { continue }
            func replace(_ pattern: String, _ template: String) -> Bool {
                let next = line.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
                guard next != line else { return false }
                lines[number - 1] = next; changed = true
                return true
            }
            if parts[2].hasPrefix("'%'"), replace(#"(\w+|\([^()]*\))\s*%\s*(\w+|\([^()]*\))"#, "scene_mod(float($1), float($2))") { continue }
            if replace(#"^(\s*(?:for\s*\()?\s*)(u?int)\s+(\w+)\s*=\s*([^;]+);"#, "$1$2 $3 = $2($4); /*scene_fit*/") { continue }
            if replace(#"^(\s*)(float|vec[234])\s+(\w+)\s*=\s*([^;]+);"#, "$1$2 $3 = scene_fit_$2($4);") { continue }
            // Not a declaration: the size is that of the name's own declaration, or of the part of it that is written.
            guard let target = matches(#"^\s*(\w+)(?:\.([xyzwrgba]+))?\s*([-+*/]?=)[^=]"#, in: line).first else { continue }
            let kinds = Set(matches(#"\b(float|u?int|vec[234])\s+(?:\w+\s*(?:=[^;,]*)?,\s*)*\#(target[1])\b"#, in: source).map { $0[1] })
            if target[2].isEmpty, target[3].count == 2, !kinds.isEmpty, kinds.isSubset(of: ["float", "int", "uint"]),
               replace(#"^(\s*)(\w+)\s*([-+*/])=\s*([^;]+);"#, "$1$2 = scene_same($2, scene_number($2) $3 scene_number($4)); /*scene_fit*/") { continue }
            let size: Int
            if !target[2].isEmpty { size = target[2].count } else if let type = matches(#"\b(float|vec[234])\s+(?:\w+\s*(?:=[^;,]*)?,\s*)*\#(target[1])\b"#, in: source).first?[1] {
                size = type == "float" ? 1 : Int(type.dropFirst(3))!
            } else { continue }
            let type = size == 1 ? "float" : "vec\(size)"
            _ = replace(#"^(\s*\w+(?:\.[xyzwrgba]+)?\s*[-+*/]?=\s*)([^;]+);"#, "$1scene_fit_\(type)($2);")
        }
        return changed ? lines.joined(separator: "\n") : nil
    }

    /// What is handed to a function of the shader may be longer than what it takes; the rest is dropped.
    private static func shortened(_ line: String, calling name: String, in source: String) -> String? {
        let kinds = matches(#"(?m)^\s*(?:void|bool|float|u?int|vec[234]|mat[234])\s+\#(name)\s*\(([^()]*)\)\s*(?:\{|$|//)"#, in: source).map { $0[1] }
        guard let kind = kinds.first, Set(kinds).count == 1 else { return nil }
        let wanted = kind.split(separator: ",").map { matches(#"^\s*(?:in\s+|const\s+)*(float|vec[234])\s+\w+\s*$"#, in: String($0)).first?[1] }
        var output = "", rest = Substring(line)
        while let found = rest.range(of: #"\b\#(name)\s*\("#, options: .regularExpression) {
            output += rest[..<found.upperBound]
            rest = rest[found.upperBound...]
            var depth = 0, arguments = [""], end: Substring.Index?
            for index in rest.indices {
                let letter = rest[index]
                if letter == ")", depth == 0 { end = index; break }
                if "([".contains(letter) { depth += 1 } else if ")]".contains(letter) { depth -= 1 }
                if letter == ",", depth == 0 { arguments.append("") } else { arguments[arguments.count - 1].append(letter) }
            }
            guard let end, arguments.count == wanted.count else { return nil }
            output += zip(arguments, wanted).map { argument, type in
                guard let type, !argument.contains("scene_fit") else { return argument }
                return "scene_fit_\(type)(\(argument.trimmingCharacters(in: .whitespaces)))"
            }.joined(separator: ", ")
            rest = rest[end...]
        }
        return output + rest
    }

    static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}

enum SceneEngineError: Error, LocalizedError {
    case shader(String), unsupported(String), graphics(String)
    var errorDescription: String? {
        switch self { case .shader(let text), .unsupported(let text), .graphics(let text): text }
    }
}

/// A linked program and the uniforms it really uses. Belongs to the engine's queue and context.
final class SceneEngineProgram {
    struct Uniform { let name: String, type: GLenum, location: GLint, count: Int }
    let id: GLuint
    let uniforms: [Uniform]
    let samplers: [(slot: Int, location: GLint)]
    let metadata: [String: SceneEngineShaderSource.Metadata]

    /// Pictures the engine makes itself and shaders ask for by name, on places no material uses.
    static let ownPictures: [String: (slot: Int, buffer: String)] = ["g_TextureShadowAtlasRaw": (14, "_rt_shadowAtlasRaw"), "g_TextureSSAO": (15, "_rt_ssao")]

    static let attributes = ["a_Position", "a_TexCoord", "a_TexCoordVec4", "a_Color", "a_TexCoordVec4C1", "a_TexCoordC2",
                             "a_Normal", "a_Tangent4", "a_BlendIndices", "a_BlendWeights"]
    /// Ribbons name the same places differently.
    static let ribbonAttributes: [(place: Int, size: Int, name: String)] = [
        (0, 4, "a_PositionVec4"), (2, 4, "a_TexCoordVec4"), (3, 4, "a_Color"), (4, 4, "a_TexCoordVec4C1"),
        (6, 4, "a_TexCoordVec4C2"), (7, 4, "a_TexCoordVec4C3"), (5, 2, "a_TexCoordC4")]
    /// What only models bring.
    static let modelAttributes: [(place: Int, name: String)] = [
        (1, "a_TexCoordVec3"), (3, "a_Color4u"), (4, "a_TexCoordC1"), (4, "a_TexCoordVec3C1"), (10, "a_PositionC1"), (11, "a_PuppetShadowData"), (12, "a_TexCoordVec3C2"),
        (13, "a_TexCoordC3"), (13, "a_TexCoordVec3C3"), (14, "a_TexCoordVec3C4"), (14, "a_TexCoordVec4C4"), (15, "a_TexCoordC5"), (15, "a_TexCoordVec3C5"), (15, "a_TexCoordVec4C5")]
    static let places: [String: Int] = Dictionary(attributes.enumerated().map { ($1, $0) } + ribbonAttributes.map { ($0.name, $0.place) } + modelAttributes.map { ($0.name, $0.place) }, uniquingKeysWith: { first, _ in first })

    init(vertex: String, fragment: String, metadata: [SceneEngineShaderSource.Metadata]) throws {
        func compile(_ source: String, _ type: GLenum) throws -> GLuint {
            let shader = glCreateShader(type)
            source.withCString { pointer in
                var text: UnsafePointer<GLchar>? = pointer
                glShaderSource(shader, 1, &text, nil)
            }
            glCompileShader(shader)
            var status: GLint = 0
            glGetShaderiv(shader, GLenum(GL_COMPILE_STATUS), &status)
            guard status != 0 else {
                var log = [GLchar](repeating: 0, count: 16384)
                glGetShaderInfoLog(shader, 16384, nil, &log)
                glDeleteShader(shader)
                throw SceneEngineError.shader(SceneEngineShaderSource.errors(String(decoding: log.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)))
            }
            return shader
        }
        /// Lets the driver point out where a value has another size than the place it is put in, and cuts it to fit there.
        func adapted(_ source: String, _ type: GLenum) throws -> GLuint {
            if let shader = try? compile(source, type) { return shader }
            if let plain = SceneEngineShaderTypes.spelledOut(source), let shader = try? compile(plain, type) { return shader }
            var source = source
            for _ in 0..<12 {
                do { return try compile(source, type) } catch {
                    guard case SceneEngineError.shader(let log) = error, let next = SceneEngineShaderSource.fitted(source, to: log) else { throw error }
                    source = next
                }
            }
            return try compile(source, type)
        }
        let first = try adapted(vertex, GLenum(GL_VERTEX_SHADER))
        defer { glDeleteShader(first) }
        let second = try adapted(fragment, GLenum(GL_FRAGMENT_SHADER))
        defer { glDeleteShader(second) }
        let program = glCreateProgram()
        glAttachShader(program, first); glAttachShader(program, second)
        for (name, place) in Self.places { glBindAttribLocation(program, GLuint(place), name) }
        glLinkProgram(program)
        var status: GLint = 0
        glGetProgramiv(program, GLenum(GL_LINK_STATUS), &status)
        guard status != 0 else {
            var log = [GLchar](repeating: 0, count: 16384)
            glGetProgramInfoLog(program, 16384, nil, &log)
            glDeleteProgram(program)
            throw SceneEngineError.shader(SceneEngineShaderSource.errors(String(decoding: log.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)))
        }
        id = program
        var count: GLint = 0
        glGetProgramiv(program, GLenum(GL_ACTIVE_UNIFORMS), &count)
        var found: [Uniform] = [], textures: [(Int, GLint)] = []
        for index in 0..<max(0, count) {
            var name = [GLchar](repeating: 0, count: 256), size: GLint = 0, type: GLenum = 0
            glGetActiveUniform(program, GLuint(index), 256, nil, &size, &type, &name)
            let text = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).replacingOccurrences(of: "[0]", with: "")
            let location = glGetUniformLocation(program, text)
            if type == GLenum(GL_SAMPLER_2D) || type == GLenum(GL_SAMPLER_2D_SHADOW) || type == GLenum(GL_SAMPLER_2D_RECT) {
                if let slot = Self.ownPictures[text]?.slot ?? Int(text.replacingOccurrences(of: "g_Texture", with: "")) { textures.append((slot, location)) }
            } else {
                found.append(Uniform(name: text, type: type, location: location, count: Int(size)))
            }
        }
        uniforms = found
        samplers = textures.map { (slot: $0.0, location: $0.1) }
        self.metadata = Dictionary(metadata.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func set(_ uniform: Uniform, _ values: [Float]) {
        func send(_ components: Int, _ call: (GLint, GLsizei, UnsafePointer<GLfloat>) -> Void) {
            var padded = values
            if padded.count == 1, components > 1, components <= 4 { padded = Array(repeating: values[0], count: components) }
            let count = min(uniform.count, padded.count / components)
            if count > 0 { padded.withUnsafeBufferPointer { call(uniform.location, GLsizei(count), $0.baseAddress!) } }
        }
        let no = GLboolean(GL_FALSE)
        switch uniform.type {
        case GLenum(GL_FLOAT): send(1) { glUniform1fv($0, $1, $2) }
        case GLenum(GL_FLOAT_VEC2): send(2) { glUniform2fv($0, $1, $2) }
        case GLenum(GL_FLOAT_VEC3): send(3) { glUniform3fv($0, $1, $2) }
        case GLenum(GL_FLOAT_VEC4): send(4) { glUniform4fv($0, $1, $2) }
        case GLenum(GL_FLOAT_MAT4): send(16) { glUniformMatrix4fv($0, $1, no, $2) }
        case GLenum(GL_FLOAT_MAT4x3): send(12) { glUniformMatrix4x3fv($0, $1, no, $2) }
        case GLenum(GL_FLOAT_MAT3): send(9) { glUniformMatrix3fv($0, $1, no, $2) }
        case GLenum(GL_INT), GLenum(GL_BOOL): if let value = values.first { glUniform1i(uniform.location, GLint(value)) }
        case GLenum(GL_UNSIGNED_INT): let numbers = values.prefix(uniform.count).map { GLuint(max(0, $0)) }; if !numbers.isEmpty { glUniform1uiv(uniform.location, GLsizei(numbers.count), numbers) }
        default: break
        }
    }
}
