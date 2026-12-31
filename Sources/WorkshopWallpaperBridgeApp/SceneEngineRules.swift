import OpenGL.GL3

/// Small rules of the published formats that need no graphics card to be decided.
enum SceneEngineRules {
    /// Whether a step, a buffer or a binding of an effect is there with these switches.
    /// Each entry of the list names switches that must all have their value; one entry that holds is enough.
    static func holds(_ conditions: Any?, _ switches: [String: Int]) -> Bool {
        guard let conditions else { return true }
        let list = conditions as? [[String: Any]] ?? (conditions as? [String: Any]).map { [$0] } ?? []
        return list.isEmpty || list.contains { entry in
            entry.allSatisfy { name, wanted in
                let value = Double(switches[name.uppercased()] ?? 0)
                guard let rule = wanted as? [String: Any] else { return SceneEngineValue.number(wanted).map { $0 == value } ?? false }
                guard let other = SceneEngineValue.number(rule["value"]) else { return false }
                return switch rule["op"] as? String {
                case "ge": value >= other
                case "gt": value > other
                case "le": value <= other
                case "lt": value < other
                case "ne": value != other
                default: value == other
                }
            }
        }
    }

    /// How a material's colour meets what is already there; the names that are missing here replace it.
    static let blending: [String: (how: Int32, source: Int32, target: Int32)] = [
        "translucent": (GL_FUNC_ADD, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA),
        "additive": (GL_FUNC_ADD, GL_SRC_ALPHA, GL_ONE),
        "screen": (GL_FUNC_ADD, GL_ONE, GL_ONE_MINUS_SRC_COLOR),
        "multiply": (GL_FUNC_ADD, GL_DST_COLOR, GL_ZERO),
        "subtractive": (GL_FUNC_REVERSE_SUBTRACT, GL_SRC_ALPHA, GL_ONE),
        "exclusion": (GL_FUNC_ADD, GL_ONE_MINUS_DST_COLOR, GL_ONE_MINUS_SRC_COLOR),
        "lighten": (GL_MAX, GL_ONE, GL_ONE),
        "darken": (GL_MIN, GL_ONE, GL_ONE),
        "modulate2x": (GL_FUNC_ADD, GL_DST_COLOR, GL_SRC_COLOR),
        "negativetint": (GL_FUNC_ADD, GL_ZERO, GL_ONE_MINUS_SRC_COLOR),
        "inversemultiply": (GL_FUNC_ADD, GL_ONE_MINUS_DST_COLOR, GL_ZERO),
        "modulatedadditive": (GL_FUNC_ADD, GL_DST_COLOR, GL_ONE)
    ]
    /// The same for shaders that have already weighed their colour with how much of it there is.
    static let weighedBlending: [String: (how: Int32, source: Int32, target: Int32)] = blending.merging([
        "multiply": (GL_FUNC_ADD, GL_DST_COLOR, GL_ONE_MINUS_SRC_ALPHA),
        "negativetint": (GL_FUNC_ADD, GL_ONE_MINUS_DST_COLOR, GL_ONE_MINUS_SRC_ALPHA),
        "inversemultiply": (GL_FUNC_ADD, GL_ZERO, GL_ONE_MINUS_SRC_COLOR)
    ]) { $1 }
    /// How a shader has to prepare its colour for each of them.
    static let preparing = ["additive": 1, "alphatocoverage": 2, "screen": 3, "multiply": 3, "exclusion": 3, "negativetint": 3, "inversemultiply": 3, "modulatedadditive": 3, "modulate2x": 4]

    /// How large a buffer of an effect is beside the picture it works on.
    static func size(_ width: Double, _ height: Double, own: (width: Double?, height: Double?), fit: Double?, scale: Double) -> (width: Int, height: Int) {
        var wide = own.width ?? width, high = own.height ?? height
        if let fit {
            if wide < high { let next = min(fit, high); wide = (wide / high * next).rounded(.towardZero); high = next }
            else { let next = min(fit, wide); high = (high / wide * next).rounded(.towardZero); wide = next }
        }
        return (max(2, Int(wide / scale)), max(2, Int(high / scale)))
    }
}
