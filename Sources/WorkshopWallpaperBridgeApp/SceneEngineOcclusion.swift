import Foundation
import OpenGL.GL3
import simd

/// How far everything solid is from the camera and which way it faces, drawn before the scene itself,
/// and how much of the light around reaches the corners in it.
final class SceneEngineOcclusion {
    let depth: SceneEngineTexture, normals: SceneEngineTexture
    /// Half the size of the picture. The rough one is smoothed into the one the scene reads.
    let rough: SceneEngineTexture, result: SceneEngineTexture
    /// The size of the result, and how many pixels of the scene each of its pixels stands for.
    var shape: [Float] { [Float(result.width), Float(result.height), Float(depth.width) / Float(result.width), Float(depth.height) / Float(result.height)] }
    private var framebuffer: GLuint = 0
    private var programs: [Int: SceneEngineProgram] = [:]

    init(width: Int, height: Int) {
        func texture(_ width: Int, _ height: Int, _ kind: Int32, _ format: Int32, _ type: Int32, _ filter: Int32) -> SceneEngineTexture {
            var id: GLuint = 0
            glGenTextures(1, &id)
            glBindTexture(GLenum(GL_TEXTURE_2D), id)
            glTexImage2D(GLenum(GL_TEXTURE_2D), 0, kind, GLsizei(width), GLsizei(height), 0, GLenum(format), GLenum(type), nil)
            for (name, value) in [(GL_TEXTURE_MIN_FILTER, filter), (GL_TEXTURE_MAG_FILTER, filter), (GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE), (GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)] {
                glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(name), value)
            }
            return SceneEngineTexture(sheets: [id], width: width, height: height)
        }
        depth = texture(width, height, GL_DEPTH_COMPONENT24, GL_DEPTH_COMPONENT, GL_FLOAT, GL_NEAREST)
        normals = texture(width, height, GL_RG8, GL_RG, GL_UNSIGNED_BYTE, GL_NEAREST)
        rough = texture((width + 1) / 2, (height + 1) / 2, GL_RG16F, GL_RG, GL_FLOAT, GL_LINEAR)
        result = texture((width + 1) / 2, (height + 1) / 2, GL_RG16F, GL_RG, GL_FLOAT, GL_LINEAR)
        var bound: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &bound)
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_DEPTH_ATTACHMENT), GLenum(GL_TEXTURE_2D), depth.id, 0)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), normals.id, 0)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(bound))
    }

    /// Draws how everything solid stands. Leaves the vertex array of a mesh bound.
    func draw(_ shapes: [SceneEngineShadows.Caster], view: SceneEngineView) throws {
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glViewport(0, 0, GLsizei(depth.width), GLsizei(depth.height))
        glDisable(GLenum(GL_BLEND)); glDisable(GLenum(GL_SAMPLE_ALPHA_TO_COVERAGE)); glFrontFace(GLenum(GL_CW))
        glEnable(GLenum(GL_DEPTH_TEST)); glDepthFunc(GLenum(GL_LEQUAL)); glDepthMask(1); glColorMask(1, 1, 1, 1)
        glClearColor(0, 0, 0, 0); glClearDepth(1); glClear(GLbitfield(GL_DEPTH_BUFFER_BIT | GL_COLOR_BUFFER_BIT))
        defer { glDisable(GLenum(GL_CULL_FACE)); glDisable(GLenum(GL_DEPTH_TEST)); glDepthMask(0) }
        for shape in shapes {
            let program = try program(joints: (shape.bones?.count ?? 0) / 12, isCut: shape.picture != nil)
            glUseProgram(program.id)
            if shape.hidesBack { glEnable(GLenum(GL_CULL_FACE)) } else { glDisable(GLenum(GL_CULL_FACE)) }
            if let picture = shape.picture, let sampler = program.samplers.first {
                glActiveTexture(GLenum(GL_TEXTURE0)); glBindTexture(GLenum(GL_TEXTURE_2D), picture); glUniform1i(sampler.location, 0)
            }
            let turn = double3x3(SIMD3(shape.place.columns.0.x, shape.place.columns.0.y, shape.place.columns.0.z),
                                 SIMD3(shape.place.columns.1.x, shape.place.columns.1.y, shape.place.columns.1.z),
                                 SIMD3(shape.place.columns.2.x, shape.place.columns.2.y, shape.place.columns.2.z))
            let facing = abs(simd_determinant(turn)) > 1e-30 ? turn.inverse.transpose : matrix_identity_double3x3
            for uniform in program.uniforms {
                switch uniform.name {
                case "place":
                    let place = view.matrix * shape.place
                    program.set(uniform, [place.columns.0, place.columns.1, place.columns.2, place.columns.3].flatMap { [Float($0.x), Float($0.y), Float($0.z), Float($0.w)] })
                case "facing": program.set(uniform, [facing.columns.0, facing.columns.1, facing.columns.2].flatMap { [Float($0.x), Float($0.y), Float($0.z)] })
                case "bones": if let bones = shape.bones { program.set(uniform, bones) }
                default: break
                }
            }
            shape.mesh.draw()
        }
    }

    private func program(joints: Int, isCut: Bool) throws -> SceneEngineProgram {
        let key = joints * 2 + (isCut ? 1 : 0)
        if let known = programs[key] { return known }
        let bend = "mat4x3 bend = bones[a_BlendIndices.x] * a_BlendWeights.x + bones[a_BlendIndices.y] * a_BlendWeights.y + bones[a_BlendIndices.z] * a_BlendWeights.z + bones[a_BlendIndices.w] * a_BlendWeights.w; point = bend * vec4(point, 1.0); normal = bend * vec4(normal, 0.0);"
        // A direction is folded onto a square: two numbers of eight bits, of which zero means that there is none.
        let made = try SceneEngineProgram(vertex: """
        #version 410 core
        uniform mat4 place;
        uniform mat3 facing;
        in vec3 a_Position;
        in vec2 a_TexCoord;
        in vec3 a_Normal;
        out vec2 spot;
        out vec3 away;
        \(joints > 0 ? "uniform mat4x3 bones[\(joints)];\nin uvec4 a_BlendIndices;\nin vec4 a_BlendWeights;" : "")
        void main() {
            vec3 point = a_Position, normal = a_Normal;
            \(joints > 0 ? bend : "")
            spot = a_TexCoord;
            away = facing * normal;
            gl_Position = place * vec4(point, 1.0);
            gl_Position.y = -gl_Position.y;
        }
        """, fragment: """
        #version 410 core
        in vec2 spot;
        in vec3 away;
        out vec2 folded;
        \(isCut ? "uniform sampler2D g_Texture0;" : "")
        void main() {
            \(isCut ? "if (texture(g_Texture0, spot).a < 0.5) discard;" : "")
            float size = abs(away.x) + abs(away.y) + abs(away.z);
            folded = vec2(0.0);
            if (size > 1e-12) {
                vec3 unit = away / size;
                vec2 flat_ = unit.z >= 0.0 ? unit.xy : (1.0 - abs(unit.yx)) * vec2(unit.x >= 0.0 ? 1.0 : -1.0, unit.y >= 0.0 ? 1.0 : -1.0);
                folded = (flat_ * 127.0 + 128.0) / 255.0;
            }
        }
        """, metadata: [])
        programs[key] = made
        return made
    }

    func delete() {
        for texture in [depth, normals, rough, result] { texture.delete() }
        glDeleteFramebuffers(1, &framebuffer)
        for program in programs.values { glDeleteProgram(program.id) }
    }
}
