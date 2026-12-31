import Foundation
import simd

/// The scene's lights as the shaders take them.
struct SceneEngineLighting {
    enum Kind: String, CaseIterable {
        case point = "lpoint", spot = "lspot", tube = "ltube", directional = "ldirectional"
        /// The kind older model shaders know; the newer ones do not see it.
        case plain = "point"

        var combo: String? {
            switch self {
            case .point: "LIGHTS_POINT"
            case .spot: "LIGHTS_SPOT"
            case .tube: "LIGHTS_TUBE"
            case .directional: "LIGHTS_DIRECTIONAL"
            case .plain: nil
            }
        }
    }

    struct Light {
        let kind: Kind
        let color, intensity, radius, exponent, inner, outer: SceneEngineValue
        /// How soft the edges of its shadows get where the original draws them softly.
        let penumbra: SceneEngineValue
        let length: Double
        /// How strongly the air around it shows its light; nil when it does not.
        let glow: (density: SceneEngineValue, exponent: SceneEngineValue)?
        let castsShadow: Bool
        /// How far each of the three views reaches that light from far away is looked at with.
        let cascades: [Double]

        init?(_ object: [String: Any], user: SceneEngineUser) {
            guard let kind = (object["light"] as? String).flatMap(Kind.init) else { return nil }
            func value(_ key: String, _ fallback: [Double]) -> SceneEngineValue { SceneEngineValue(object[key], user: user, fallback: fallback) }
            self.kind = kind
            color = value("color", [1, 1, 1]); intensity = value("intensity", [1]); radius = value("radius", [1000]); penumbra = value("penumbra", [0])
            exponent = value("exponent", [2]); inner = value("innercone", [20]); outer = value("outercone", [45])
            length = value("length", [100]).base[0]
            glow = (kind == .point || kind == .spot) && SceneEngineValue.bool(object["castvolumetrics"], user: user, fallback: false)
                ? (value("density", [2]), value("volumetricsexponent", [1])) : nil
            castsShadow = Self.castsShadow(object, kind: kind, user: user)
            cascades = [("cascadedistance0", 3), ("cascadedistance1", 10), ("cascadedistance2", 100)].map { value($0.0, [$0.1]).base[0] }
        }

        static func castsShadow(_ object: [String: Any], kind: Kind, user: SceneEngineUser) -> Bool {
            [.point, .spot, .directional].contains(kind) && SceneEngineValue.bool(object["castshadow"], user: user, fallback: false)
        }
    }

    /// One light at one moment: colour times strength, place and the way it points.
    struct Shining {
        let kind: Kind
        var color = SIMD3<Double>(), radius = 1.0, exponent = 2.0, inner = 1.0, outer = 0.0
        /// The colour alone, and the glow of the air: strength, density and how fast it fades outwards.
        var tint = SIMD3<Double>(), glow: (strength: Double, density: Double, exponent: Double)?
        var castsShadow = false, cascades: [Double] = [], penumbra = 0.0, shadow: SceneEngineShadows.Part?
        var origin = SIMD3<Double>(), end = SIMD3<Double>(), direction = SIMD3<Double>(1, 0, 0)
    }

    /// How many lights of each kind the shaders are built for.
    var counts: [Kind: Int] = [:]
    /// Whether anything in the scene stands in a light that throws shadows.
    var hasShadows = false
    /// How finely their edges are drawn, 1...4.
    var shadowSteps = 4
    /// Whether edges grow softer with distance.
    var softensShadows = false
    private var values: [String: [Float]] = [:]

    var combos: [String: Int] {
        Dictionary(uniqueKeysWithValues: Kind.allCases.compactMap { kind in kind.combo.map { ($0, counts[kind] ?? 0) } })
            .merging(hasShadows ? ["LIGHTS_SHADOW_MAPPING": 1, "LIGHTS_SHADOW_MAPPING_QUALITY": shadowSteps, "SHADOW_PCSS_ENABLED": softensShadows ? 1 : 0] : [:]) { $1 }
    }

    mutating func update(_ lights: [Shining]) {
        func four(_ value: SIMD3<Double>, _ last: Double) -> [Float] { [Float(value.x), Float(value.y), Float(value.z), Float(last)] }
        func list(_ kind: Kind, _ name: String, _ part: (Shining) -> [Float]) {
            let own = lights.filter { $0.kind == kind }.prefix(counts[kind] ?? 0)
            values[name] = own.flatMap(part) + [Float](repeating: 0, count: max(0, (counts[kind] ?? 0) - own.count) * 4)
        }
        list(.point, "g_LPoint_Color") { four($0.color, $0.radius) }
        list(.point, "g_LPoint_Origin") { four($0.origin, $0.exponent) }
        list(.spot, "g_LSpot_Color") { four($0.color, $0.radius) }
        list(.spot, "g_LSpot_Origin") { four($0.origin, $0.inner) }
        list(.spot, "g_LSpot_Direction") { four($0.direction, $0.outer) }
        list(.spot, "scene_LSpot_Exponent") { four(.zero, $0.exponent) }
        list(.tube, "g_LTube_Color") { four($0.color, $0.radius) }
        list(.tube, "g_LTube_OriginA") { four($0.origin, $0.exponent) }
        list(.tube, "g_LTube_OriginB") { four($0.end, 0) }
        // Light from far away has no reach; shaders multiply by this number, so it says nothing.
        list(.directional, "g_LDirectional_Color") { four($0.color, 1) }
        list(.directional, "g_LDirectional_Direction") { four(-$0.direction, 0) }
        if hasShadows {
            func tiles(_ lamp: Shining, _ count: Int) -> [Float] {
                let own = lamp.shadow?.tiles ?? []
                return (0..<count).flatMap { index in own.indices.contains(index) ? [Float(own[index].x), Float(own[index].y), Float(own[index].z), Float(own[index].w)] : [0, 0, 0, 0] }
            }
            func matrices(_ lamp: Shining, _ count: Int) -> [Float] {
                let own = lamp.shadow?.matrices ?? []
                return (0..<count).flatMap { index -> [Float] in
                    let matrix = own.indices.contains(index) ? own[index] : matrix_identity_double4x4
                    return [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [Float($0.x), Float($0.y), Float($0.z), Float($0.w)] }
                }
            }
            func fill(_ kind: Kind, _ name: String, _ size: Int, _ part: (Shining) -> [Float]) {
                let own = lights.filter { $0.kind == kind }.prefix(counts[kind] ?? 0)
                values[name] = own.flatMap(part) + [Float](repeating: 0, count: max(0, (counts[kind] ?? 0) - own.count) * size)
            }
            list(.point, "scene_LPoint_Tile") { tiles($0, 1) }
            list(.point, "scene_LPoint_Projection") { lamp in let four = lamp.shadow?.projection ?? .zero; return [Float(four.x), Float(four.y), Float(four.z), Float(four.w)] }
            list(.spot, "scene_LSpot_Tile") { tiles($0, 1) }
            list(.point, "scene_LPoint_Penumbra") { four(.zero, $0.penumbra) }
            list(.spot, "scene_LSpot_Penumbra") { four(.zero, $0.penumbra) }
            list(.spot, "scene_LSpot_Projection") { lamp in let four = lamp.shadow?.projection ?? .zero; return [Float(four.x), Float(four.y), Float(four.z), Float(four.w)] }
            fill(.directional, "scene_LDirectional_Softness", 12) { lamp in
                let own = lamp.shadow?.softness ?? []
                return (0..<3).flatMap { index in own.indices.contains(index) ? [Float(lamp.penumbra * own[index].x), Float(own[index].y), 0, 0] : [0, 0, 0, 0] }
            }
            fill(.spot, "scene_LSpot_Matrix", 16) { matrices($0, 1) }
            fill(.directional, "scene_LDirectional_Tile", 12) { tiles($0, 3) }
            fill(.directional, "scene_LDirectional_Matrix", 48) { matrices($0, 3) }
        }
        // The older shaders have room for four lights and divide by the radius, which must not be zero.
        let plain = lights.filter { $0.kind == .plain }.prefix(4)
        values["g_LightsPosition"] = plain.flatMap { [Float($0.origin.x), Float($0.origin.y), Float($0.origin.z)] } + [Float](repeating: 0, count: (4 - plain.count) * 3)
        // The shader that takes these divides by the square of the distance alone.
        let strong = plain.map { $0.color * $0.radius * $0.radius } + [SIMD3<Double>](repeating: .zero, count: 4 - plain.count)
        values["g_LightsColorPremultiplied"] = (0..<3).flatMap { four(strong[$0], strong[3][$0]) }
        values["g_LightsColorRadius"] = plain.flatMap { four($0.color, max(0.001, $0.radius)) } + (0..<(4 - plain.count)).flatMap { _ in [0, 0, 0, 1] as [Float] }
    }

    func uniform(_ name: String) -> [Float]? { values[name] }

    /// What `#require LightingV1` stands for: the light of every lamp of the scene on one point.
    /// The arithmetic of a single lamp comes from the headers the shader includes itself.
    static let source = """
    #if LIGHTS_POINT
    uniform vec4 g_LPoint_Color[LIGHTS_POINT];
    uniform vec4 g_LPoint_Origin[LIGHTS_POINT];
    #endif
    #if LIGHTS_SPOT
    uniform vec4 g_LSpot_Color[LIGHTS_SPOT];
    uniform vec4 g_LSpot_Origin[LIGHTS_SPOT];
    uniform vec4 g_LSpot_Direction[LIGHTS_SPOT];
    uniform vec4 scene_LSpot_Exponent[LIGHTS_SPOT];
    #endif
    #if LIGHTS_TUBE
    uniform vec4 g_LTube_Color[LIGHTS_TUBE];
    uniform vec4 g_LTube_OriginA[LIGHTS_TUBE];
    uniform vec4 g_LTube_OriginB[LIGHTS_TUBE];
    #endif
    #if LIGHTS_DIRECTIONAL
    uniform vec4 g_LDirectional_Color[LIGHTS_DIRECTIONAL];
    uniform vec4 g_LDirectional_Direction[LIGHTS_DIRECTIONAL];
    #endif

    #if LIGHTS_SHADOW_MAPPING && LIGHTING
    #ifdef SHADOW_ATLAS_SAMPLER
    #define SCENE_SHADOWS
    // Newer engine files hand more to the same functions.
    #ifdef SHADOW_CASCADE_LAST_FADE_FRACTION
    #if SHADOW_PCSS_ACTIVE
    #define SCENE_STEP(found) (abs((found).x) + abs((found).y) < 0.25 ? (found) : vec3(0.0))
    #define SCENE_NOISE gl_FragCoord.xy
    #else
    #define SCENE_STEP(found) vec3(0.0)
    #define SCENE_NOISE vec2(0.0)
    #endif
    #define SCENE_SHADOW(spot, tile, spread, wide, right, below) PerformShadowMapping(spot, tile, spread, wide, SCENE_NOISE, SCENE_STEP((right) - (spot)), SCENE_STEP((below) - (spot)))
    #define SCENE_FAR_SHADOW(spot, tile, spread, right, below) PerformDirectionalShadowMapping(spot, tile, spread, SCENE_NOISE, SCENE_STEP((right) - (spot)), SCENE_STEP((below) - (spot)))
    #define SCENE_POINT_PLACE(place, i) CalculateProjectedCoordsPoint(place, g_LPoint_Origin[i].xyz, vec2(0.98), scene_LPoint_Projection[i], scene_LPoint_Tile[i])
    #define SCENE_POINT_SHADOW(place, i) PerformPointShadowMapping(SCENE_POINT_PLACE(place, i), scene_LPoint_Tile[i], scene_LPoint_Projection[i], scene_LPoint_Penumbra[i].w, SCENE_NOISE, SCENE_STEP(SCENE_POINT_PLACE(place + placeRight, i).xyz - SCENE_POINT_PLACE(place, i).xyz), SCENE_STEP(SCENE_POINT_PLACE(place + placeBelow, i).xyz - SCENE_POINT_PLACE(place, i).xyz))
    #define SCENE_FADE(spot, lit) mix(lit, 1.0, CalculateLastShadowCascadeFade((spot).xy))
    #else
    #define SCENE_SHADOW(spot, tile, spread, wide, right, below) PerformShadowMapping(spot, tile)
    #define SCENE_FAR_SHADOW(spot, tile, spread, right, below) PerformShadowMapping(spot, tile)
    #define SCENE_POINT_SHADOW(place, i) PerformPointShadowMapping(CalculateProjectedCoordsPoint(place, g_LPoint_Origin[i].xyz, scene_LPoint_Projection[i], scene_LPoint_Tile[i]))
    #define SCENE_FADE(spot, lit) lit
    #endif
    #endif
    #endif
    #ifdef SCENE_SHADOWS
    #if LIGHTS_POINT
    uniform vec4 scene_LPoint_Tile[LIGHTS_POINT];
    uniform vec4 scene_LPoint_Projection[LIGHTS_POINT];
    uniform vec4 scene_LPoint_Penumbra[LIGHTS_POINT];
    #endif
    #if LIGHTS_SPOT
    uniform vec4 scene_LSpot_Tile[LIGHTS_SPOT];
    uniform mat4 scene_LSpot_Matrix[LIGHTS_SPOT];
    uniform vec4 scene_LSpot_Projection[LIGHTS_SPOT];
    uniform vec4 scene_LSpot_Penumbra[LIGHTS_SPOT];
    #endif
    #if LIGHTS_DIRECTIONAL
    uniform vec4 scene_LDirectional_Tile[LIGHTS_DIRECTIONAL * 3];
    uniform mat4 scene_LDirectional_Matrix[LIGHTS_DIRECTIONAL * 3];
    uniform vec4 scene_LDirectional_Softness[LIGHTS_DIRECTIONAL * 3];
    #endif
    #endif

    vec3 PerformLighting_V1(vec3 place, vec3 surface, vec3 normal, vec3 toViewer, vec3 specularTint, vec3 reflectance, float roughness, float metallic)
    {
        vec3 sum = vec3(0.0);
    #ifdef SCENE_SHADOWS
    #if SHADOW_PCSS_ACTIVE
        // How the place changes from one pixel to the next, so that a wide edge follows a slanted surface.
        vec3 placeRight = dFdx(place), placeBelow = dFdy(place);
    #else
        vec3 placeRight = vec3(0.0), placeBelow = vec3(0.0);
    #endif
    #endif
    #if LIGHTS_POINT
        for (int i = 0; i < LIGHTS_POINT; ++i)
        {
            float lit = 1.0;
    #ifdef SCENE_SHADOWS
            if (scene_LPoint_Tile[i].z > 0.0)
                lit = SCENE_POINT_SHADOW(place, i);
    #endif
            sum += ComputePBRLightShadow(normal, g_LPoint_Origin[i].xyz - place, toViewer, surface, g_LPoint_Color[i].rgb, max(g_LPoint_Color[i].w, 0.0001),
                g_LPoint_Origin[i].w, specularTint, reflectance, roughness, metallic, lit);
        }
    #endif
    #if LIGHTS_SPOT
        for (int i = 0; i < LIGHTS_SPOT; ++i)
        {
            vec3 toLight = g_LSpot_Origin[i].xyz - place;
            float cone = smoothstep(g_LSpot_Direction[i].w, g_LSpot_Origin[i].w, -dot(normalize(toLight), g_LSpot_Direction[i].xyz));
            float lit = 1.0;
    #ifdef SCENE_SHADOWS
            if (scene_LSpot_Tile[i].z > 0.0 && cone > 0.0) lit = SCENE_SHADOW(CalculateProjectedCoords(place, scene_LSpot_Matrix[i]), scene_LSpot_Tile[i], scene_LSpot_Projection[i], scene_LSpot_Penumbra[i].w,
                CalculateProjectedCoords(place + placeRight, scene_LSpot_Matrix[i]), CalculateProjectedCoords(place + placeBelow, scene_LSpot_Matrix[i]));
    #endif
            sum += ComputePBRLightShadow(normal, toLight, toViewer, surface, g_LSpot_Color[i].rgb * cone, max(g_LSpot_Color[i].w, 0.0001),
                scene_LSpot_Exponent[i].w, specularTint, reflectance, roughness, metallic, lit);
        }
    #endif
    #if LIGHTS_TUBE
        for (int i = 0; i < LIGHTS_TUBE; ++i)
            sum += ComputePBRLightShadow(normal, PointSegmentDelta(place, g_LTube_OriginA[i].xyz, g_LTube_OriginB[i].xyz), toViewer, surface, g_LTube_Color[i].rgb,
                max(g_LTube_Color[i].w, 0.0001), g_LTube_OriginA[i].w, specularTint, reflectance, roughness, metallic, 1.0);
    #endif
    #if LIGHTS_DIRECTIONAL
        for (int i = 0; i < LIGHTS_DIRECTIONAL; ++i)
        {
            float lit = 1.0;
    #ifdef SCENE_SHADOWS
            for (int j = i * 3; j < i * 3 + 3; ++j)
            {
                if (scene_LDirectional_Tile[j].z <= 0.0) break;
                vec4 found = CalculateProjectedCoordsCascades(place, scene_LDirectional_Matrix[j]);
                if (found.w > 0.5) continue;
                lit = SCENE_FAR_SHADOW(found.xyz, scene_LDirectional_Tile[j], scene_LDirectional_Softness[j],
                    CalculateProjectedCoords(place + placeRight, scene_LDirectional_Matrix[j]), CalculateProjectedCoords(place + placeBelow, scene_LDirectional_Matrix[j]));
                if (j == i * 3 + 2) lit = SCENE_FADE(found, lit);
                break;
            }
    #endif
            sum += ComputePBRLightShadowInfinite(normal, g_LDirectional_Direction[i].xyz, toViewer, surface, g_LDirectional_Color[i].rgb,
                specularTint, reflectance, roughness, metallic, lit);
        }
    #endif
        return sum;
    }

    """
}
