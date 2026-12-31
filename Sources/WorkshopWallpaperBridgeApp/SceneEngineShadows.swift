import Foundation
import OpenGL.GL3
import simd

/// One picture of how far the light of each lamp gets, seen from the lamps. The headers of the shaders say how it is laid out.
final class SceneEngineShadows {
    /// What one lamp needs to find its part again.
    struct Part {
        /// Where the part starts and how large it is, as a share of the whole picture.
        var tiles: [SIMD4<Double>] = []
        /// From the scene to each tile, with depth from zero to one.
        var matrices: [double4x4] = []
        /// How depth is spread in front of a lamp. For light from far away: how deep the first tile reaches and how wide it is.
        var projection = SIMD4<Double>()
        /// For light from far away: the widest edge, and how fast edges widen with depth.
        var softness: [SIMD4<Double>] = []
    }

    struct Caster { let mesh: SceneEngineMesh; let place: double4x4; let bones: [Float]?; let picture: GLuint?; let hidesBack: Bool }

    private struct Job { let x: Int, y: Int, width: Int, height: Int, matrix: double4x4 }

    /// Each part is two faces wide and three high.
    private static let columns = 4, most = 12
    /// How much wider the edge of a shadow gets on its way, for light from far away.
    private static let spread = 0.05
    private let face: Int
    private let cells: Int
    let texture: SceneEngineTexture
    private var framebuffer: GLuint = 0
    /// Reads the plain depth instead of comparing with it.
    private(set) var plain: GLuint = 0
    private var programs: [Int: SceneEngineProgram] = [:]
    private var used = 0
    private var jobs: [Job] = []

    init(lamps: Int, face: Int = 512) {
        self.face = face
        cells = min(Self.most, max(1, lamps))
        let width = min(cells, Self.columns) * face * 2, height = (cells + Self.columns - 1) / Self.columns * face * 3
        var id: GLuint = 0, bound: GLint = 0
        glGenTextures(1, &id)
        glBindTexture(GLenum(GL_TEXTURE_2D), id)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_DEPTH_COMPONENT24, GLsizei(width), GLsizei(height), 0, GLenum(GL_DEPTH_COMPONENT), GLenum(GL_FLOAT), nil)
        for (name, value) in [(GL_TEXTURE_MIN_FILTER, GL_LINEAR), (GL_TEXTURE_MAG_FILTER, GL_LINEAR), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE),
                              (GL_TEXTURE_COMPARE_MODE, GL_COMPARE_REF_TO_TEXTURE), (GL_TEXTURE_COMPARE_FUNC, GL_LEQUAL)] {
            glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(name), value)
        }
        texture = SceneEngineTexture(sheets: [id], width: width, height: height)
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &bound)
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_DEPTH_ATTACHMENT), GLenum(GL_TEXTURE_2D), id, 0)
        glDrawBuffer(GLenum(GL_NONE)); glReadBuffer(GLenum(GL_NONE))
        glGenSamplers(1, &plain)
        for (name, value) in [(GL_TEXTURE_MIN_FILTER, GL_NEAREST), (GL_TEXTURE_MAG_FILTER, GL_NEAREST), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE),
                              (GL_TEXTURE_COMPARE_MODE, GL_NONE)] { glSamplerParameteri(plain, GLenum(name), value) }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(bound))
    }

    // MARK: Laying out

    func begin() { used = 0; jobs = [] }

    private func cell(_ width: Int, _ height: Int) -> (x: Int, y: Int, tile: SIMD4<Double>)? {
        guard used < cells else { return nil }
        let x = used % Self.columns * face * 2, y = used / Self.columns * face * 3
        used += 1
        return (x, y, SIMD4(Double(x) / Double(texture.width), Double(y) / Double(texture.height), Double(width) / Double(texture.width), Double(height) / Double(texture.height)))
    }

    /// Reserves room for a lamp, or gives nothing when there is none left.
    func add(_ lamp: SceneEngineLighting.Shining, view: SceneEngineView) -> Part? {
        switch lamp.kind {
        case .point: addPoint(lamp)
        case .spot: addSpot(lamp)
        case .directional: addDirectional(lamp, view: view)
        default: nil
        }
    }

    private func addPoint(_ lamp: SceneEngineLighting.Shining) -> Part? {
        guard let cell = cell(face * 2, face * 3) else { return nil }
        let far = lamp.radius, near = far * 0.01, projection = SIMD4(far / (near - far), near * far / (near - far), -1, 0)
        for (index, view) in Self.faces(around: lamp.origin).enumerated() {
            // A little of the neighbouring faces is drawn as well, for the soft edges.
            let project = double4x4(SIMD4(0.98, 0, 0, 0), SIMD4(0, 0.98, 0, 0), SIMD4(0, 0, projection.x, projection.z), SIMD4(0, 0, projection.y, projection.w))
            jobs.append(Job(x: cell.x + index % 2 * face, y: cell.y + index / 2 * face, width: face, height: face, matrix: project * view))
        }
        return Part(tiles: [cell.tile], projection: projection)
    }

    /// The six ways a lamp looks: along each axis, forwards and back.
    static func faces(around origin: SIMD3<Double>) -> [double4x4] {
        let x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1)
        return [(z, y, -x), (-z, y, x), (x, z, -y), (x, -z, y), (-x, y, -z), (x, y, z)].map { right, up, back in view(origin, right, up, back) }
    }

    private static func view(_ origin: SIMD3<Double>, _ right: SIMD3<Double>, _ up: SIMD3<Double>, _ back: SIMD3<Double>) -> double4x4 {
        double4x4(SIMD4(right.x, up.x, back.x, 0), SIMD4(right.y, up.y, back.y, 0), SIMD4(right.z, up.z, back.z, 0), SIMD4(-dot(right, origin), -dot(up, origin), -dot(back, origin), 1))
    }

    private static func across(_ direction: SIMD3<Double>) -> (right: SIMD3<Double>, up: SIMD3<Double>) {
        let right = normalize(cross(abs(direction.y) < 0.95 ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1), -direction))
        return (right, cross(-direction, right))
    }

    private func addSpot(_ lamp: SceneEngineLighting.Shining) -> Part? {
        let side = face * 2
        guard let cell = cell(side, side) else { return nil }
        let (right, up) = Self.across(lamp.direction), far = lamp.radius, near = far * 0.01
        let wide = 1 / tan(min(1.5, acos(min(1, max(-1, lamp.outer))) * 1.02))
        let project = double4x4(SIMD4(wide, 0, 0, 0), SIMD4(0, wide, 0, 0), SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, near * far / (near - far), 0))
        let matrix = project * Self.view(lamp.origin, right, up, -lamp.direction)
        jobs.append(Job(x: cell.x, y: cell.y, width: side, height: side, matrix: matrix))
        return Part(tiles: [cell.tile], matrices: [matrix], projection: SIMD4(far / (near - far), near * far / (near - far), -1, 0))
    }

    /// Light from far away is looked at three times, each time with a wider and coarser view around the camera.
    private func addDirectional(_ lamp: SceneEngineLighting.Shining, view: SceneEngineView) -> Part? {
        let side = face * 2, (right, up) = Self.across(lamp.direction)
        var part = Part()
        for reach in lamp.cascades {
            guard let cell = cell(side, side) else { return nil }
            let wide = max(0.001, reach) * 0.75, texel = wide * 2 / Double(side), deep = wide * 4 + 100
            var middle = view.eye - view.forward * reach * 0.5
            // In whole steps, or the edges of the shadows would swim when the camera moves.
            for axis in [right, up] { let along = dot(middle, axis); middle += axis * ((along / texel).rounded() * texel - along) }
            let project = double4x4(SIMD4(1 / wide, 0, 0, 0), SIMD4(0, 1 / wide, 0, 0), SIMD4(0, 0, -1 / (2 * deep), 0), SIMD4(0, 0, 0.5, 1))
            let matrix = project * Self.view(middle, right, up, -lamp.direction)
            jobs.append(Job(x: cell.x, y: cell.y, width: side, height: side, matrix: matrix))
            part.tiles.append(cell.tile); part.matrices.append(matrix)
            part.softness.append(SIMD4(1, 2 * deep * Self.spread / (24 * texel), 0, 0))
        }
        return part
    }

    // MARK: Drawing

    /// Draws everything that is in the way of the light. Leaves the vertex array of a mesh bound.
    func draw(_ casters: [Caster]) throws {
        guard !jobs.isEmpty else { return }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glDisable(GLenum(GL_BLEND)); glDisable(GLenum(GL_SAMPLE_ALPHA_TO_COVERAGE)); glFrontFace(GLenum(GL_CW))
        glEnable(GLenum(GL_DEPTH_TEST)); glDepthFunc(GLenum(GL_LEQUAL)); glDepthMask(1)
        glEnable(GLenum(GL_POLYGON_OFFSET_FILL)); glPolygonOffset(2, 4)
        glClearDepth(1); glClear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        defer { glDisable(GLenum(GL_POLYGON_OFFSET_FILL)); glDisable(GLenum(GL_CULL_FACE)); glDisable(GLenum(GL_DEPTH_TEST)); glDepthMask(0) }
        var deeper = matrix_identity_double4x4
        deeper.columns.2.z = 2; deeper.columns.3.z = -1
        for caster in casters {
            let program = try program(joints: (caster.bones?.count ?? 0) / 12, isCut: caster.picture != nil)
            glUseProgram(program.id)
            // A sky around everything is only there from the inside and lets light through.
            if caster.hidesBack { glEnable(GLenum(GL_CULL_FACE)) } else { glDisable(GLenum(GL_CULL_FACE)) }
            if let picture = caster.picture, let sampler = program.samplers.first {
                glActiveTexture(GLenum(GL_TEXTURE0)); glBindTexture(GLenum(GL_TEXTURE_2D), picture); glUniform1i(sampler.location, 0)
            }
            let place = program.uniforms.first { $0.name == "place" }
            if let bones = caster.bones, let uniform = program.uniforms.first(where: { $0.name == "bones" }) { program.set(uniform, bones) }
            for job in jobs {
                glViewport(GLint(job.x), GLint(job.y), GLsizei(job.width), GLsizei(job.height))
                let matrix = deeper * job.matrix * caster.place
                if let place { program.set(place, [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [Float($0.x), Float($0.y), Float($0.z), Float($0.w)] }) }
                caster.mesh.draw()
            }
        }
    }

    private func program(joints: Int, isCut: Bool) throws -> SceneEngineProgram {
        let key = joints * 2 + (isCut ? 1 : 0)
        if let known = programs[key] { return known }
        let made = try SceneEngineProgram(vertex: """
        #version 410 core
        uniform mat4 place;
        in vec3 a_Position;
        in vec2 a_TexCoord;
        out vec2 spot;
        \(joints > 0 ? "uniform mat4x3 bones[\(joints)];\nin uvec4 a_BlendIndices;\nin vec4 a_BlendWeights;" : "")
        void main() {
            vec3 point = a_Position;
            \(joints > 0 ? "point = (bones[a_BlendIndices.x] * a_BlendWeights.x + bones[a_BlendIndices.y] * a_BlendWeights.y + bones[a_BlendIndices.z] * a_BlendWeights.z + bones[a_BlendIndices.w] * a_BlendWeights.w) * vec4(point, 1.0);" : "")
            spot = a_TexCoord;
            gl_Position = place * vec4(point, 1.0);
            gl_Position.y = -gl_Position.y;
        }
        """, fragment: """
        #version 410 core
        in vec2 spot;
        \(isCut ? "uniform sampler2D g_Texture0;" : "")
        void main() { \(isCut ? "if (texture(g_Texture0, spot).a < 0.5) discard;" : "") }
        """, metadata: [])
        programs[key] = made
        return made
    }

    func delete() {
        texture.delete()
        glDeleteFramebuffers(1, &framebuffer); glDeleteSamplers(1, &plain)
        for program in programs.values { glDeleteProgram(program.id) }
    }
}
