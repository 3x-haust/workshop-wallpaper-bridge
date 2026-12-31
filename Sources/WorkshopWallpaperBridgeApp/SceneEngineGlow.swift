import Foundation
import OpenGL.GL3
import simd

/// Where the glow of lamps in the air is worked out: how deep the scene and each lamp's light reach, and the light gathered in between.
final class SceneEngineGlow {
    let ball: SceneEngineMesh, cone: SceneEngineMesh
    /// How deep the scene is, where a lamp's light ends, the light, and room for softening it.
    let scene: SceneEngineTexture, back: SceneEngineTexture, light: SceneEngineTexture, spare: SceneEngineTexture
    private var sceneFramebuffer: GLuint = 0, backFramebuffer: GLuint = 0
    private let program: SceneEngineProgram

    init(width: Int, height: Int, isDeep: Bool) throws {
        ball = .ball(); cone = .cone()
        let half = (max(1, width / 2), max(1, height / 2))
        scene = Self.depth(width, height); back = Self.depth(half.0, half.1)
        light = .empty(width: half.0, height: half.1, isDeep: isDeep); spare = .empty(width: half.0, height: half.1, isDeep: isDeep)
        program = try SceneEngineProgram(vertex: """
        #version 410 core
        uniform mat4 place;
        in vec3 a_Position;
        void main() { gl_Position = place * vec4(a_Position, 1.0); gl_Position.y = -gl_Position.y; }
        """, fragment: "#version 410 core\nvoid main() {}\n", metadata: [])
        var bound: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &bound)
        for (framebuffer, texture) in [(\SceneEngineGlow.sceneFramebuffer, scene), (\.backFramebuffer, back)] {
            glGenFramebuffers(1, &self[keyPath: framebuffer])
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), self[keyPath: framebuffer])
            glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_DEPTH_ATTACHMENT), GLenum(GL_TEXTURE_2D), texture.id, 0)
            glDrawBuffer(GLenum(GL_NONE)); glReadBuffer(GLenum(GL_NONE))
        }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(bound))
    }

    private static func depth(_ width: Int, _ height: Int) -> SceneEngineTexture {
        var id: GLuint = 0
        glGenTextures(1, &id)
        glBindTexture(GLenum(GL_TEXTURE_2D), id)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_DEPTH_COMPONENT24, GLsizei(width), GLsizei(height), 0, GLenum(GL_DEPTH_COMPONENT), GLenum(GL_FLOAT), nil)
        for (name, value) in [(GL_TEXTURE_MIN_FILTER, GL_NEAREST), (GL_TEXTURE_MAG_FILTER, GL_NEAREST), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)] {
            glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(name), value)
        }
        return SceneEngineTexture(sheets: [id], width: width, height: height)
    }

    /// Takes over how deep the scene is; without anything solid in it, it goes on without end.
    func readDepth(from framebuffer: GLuint?) {
        glBindFramebuffer(GLenum(GL_DRAW_FRAMEBUFFER), sceneFramebuffer)
        guard let framebuffer else { glDepthMask(1); glClearDepth(1); glClear(GLbitfield(GL_DEPTH_BUFFER_BIT)); return }
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), framebuffer)
        let width = GLint(scene.width), height = GLint(scene.height)
        glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLbitfield(GL_DEPTH_BUFFER_BIT), GLenum(GL_NEAREST))
    }

    /// Notes where the light of a lamp ends, seen from the camera.
    func drawBack(_ mesh: SceneEngineMesh, place: double4x4) {
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), backFramebuffer)
        glViewport(0, 0, GLsizei(back.width), GLsizei(back.height))
        glDepthMask(1); glClearDepth(1); glClear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        glEnable(GLenum(GL_DEPTH_TEST)); glDepthFunc(GLenum(GL_ALWAYS))
        glEnable(GLenum(GL_CULL_FACE)); glFrontFace(GLenum(GL_CW)); glCullFace(GLenum(GL_FRONT))
        glUseProgram(program.id)
        for uniform in program.uniforms {
            program.set(uniform, [place.columns.0, place.columns.1, place.columns.2, place.columns.3].flatMap { [Float($0.x), Float($0.y), Float($0.z), Float($0.w)] })
        }
        mesh.draw()
        glCullFace(GLenum(GL_BACK)); glDisable(GLenum(GL_CULL_FACE)); glDisable(GLenum(GL_DEPTH_TEST)); glDepthMask(0)
    }

    func delete() {
        ball.delete(); cone.delete()
        for texture in [scene, back, light, spare] { texture.delete() }
        glDeleteFramebuffers(1, &sceneFramebuffer); glDeleteFramebuffers(1, &backFramebuffer)
        glDeleteProgram(program.id)
    }

    /// From the shape around a lamp to the scene.
    static func place(_ lamp: SceneEngineLighting.Shining, isCone: Bool) -> double4x4 {
        let forward = lamp.direction, side = simd_normalize(simd_cross(abs(forward.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0), forward))
        let wide = isCone ? lamp.radius * tan(acos(min(1, max(-1, lamp.outer)))) : lamp.radius
        return double4x4(SIMD4(side * wide, 0), SIMD4(simd_cross(forward, side) * wide, 0), SIMD4(forward * lamp.radius, 0), SIMD4(lamp.origin, 1))
    }

    /// Whether the front of the shape may lie behind the camera.
    static func surrounds(_ eye: SIMD3<Double>, _ lamp: SceneEngineLighting.Shining, isCone: Bool, near: Double) -> Bool {
        let offset = eye - lamp.origin, distance = simd_length(offset), margin = near * 2 + lamp.radius * 0.02
        guard distance < lamp.radius * 1.02 / (isCone ? max(0.05, lamp.outer) : 1) + margin else { return false }
        guard isCone, distance > margin else { return true }
        let along = simd_dot(offset, lamp.direction), across = simd_length(offset - lamp.direction * along)
        return along > -margin && across < max(0, along) * tan(acos(lamp.outer)) + margin * 2
    }
}
