import Foundation
import simd

/// Reads the `MDLV` container in the versions scenes have used so far.
public struct SceneModelDecoder: Sendable {
    public enum Failure: Error, LocalizedError {
        case unsupported, damaged
        public var errorDescription: String? {
            switch self {
            case .unsupported: "The model is in a format this version does not know."
            case .damaged: "The model file is damaged."
            }
        }
    }

    public init() {}

    public func decode(_ data: Data) throws -> SceneModel {
        var reader = Reader(data: data)
        let version = try reader.section("MDLV")
        guard (1...26).contains(version) else { throw Failure.unsupported }
        let shared = try reader.number(), looks = try reader.number(), count = try reader.number()
        guard (1...64).contains(looks), (1...1024).contains(count) else { throw Failure.damaged }
        var meshes: [SceneModel.Mesh] = [], total = 0
        for _ in 0..<count { meshes.append(try mesh(&reader, version: version, looks: looks, shared: shared, &total)) }
        var variants: SceneModel.Variants?
        if version >= 26 {
            let marks = try reader.number()
            for _ in 0..<(try reader.number()) {
                try reader.skip(2)
                for _ in 0..<(try reader.number()) { try reader.skip(try reader.number() * 4) }
            }
            // Notes for lamps nobody reads lie between; what comes after them is found by its name.
            if marks & 8 != 0, marks & 4 == 0 { var next = reader; if let found = try? self.variants(&next) { variants = found; reader = next } }
            if reader.sectionName() == nil, let next = reader.nextSection() { reader.offset = next }
        }
        var skeleton = Skeleton(), animations: [SceneModel.Animation] = [], attachments: [SceneModel.Attachment] = []
        while reader.left >= 9, let name = reader.sectionName() {
            let version = try reader.section(name)
            guard version > 0 else { continue }
            let end = try reader.number()
            guard end >= reader.offset, end <= data.count else { throw Failure.damaged }
            switch name {
            case "MDLS": skeleton = try self.skeleton(&reader, version: version, end: end)
            case "MDAT": attachments = (try? self.attachments(&reader, joints: skeleton.joints.count)) ?? []
            case "MDMP": try? morphs(&reader, &meshes)
            case "MDLA": animations = try self.animations(&reader, version: version, skeleton, meshes: meshes.count, end: end)
            default: break
            }
            reader.offset = end
        }
        if version < 26 { for index in skeleton.joints.indices { skeleton.joints[index].sway?.adaptFromOlderFile() } }
        return SceneModel(meshes: meshes, joints: skeleton.joints, animations: animations, attachments: attachments, limbs: skeleton.limbs, boxes: skeleton.boxes, orders: skeleton.orders, variants: variants)
    }

    private func mesh(_ reader: inout Reader, version: Int, looks: Int, shared: Int, _ total: inout Int) throws -> SceneModel.Mesh {
        let materials = try (0..<looks).map { _ in try reader.text() }
        let marks = version >= 4 ? try reader.number() : 0, rows = marks & 2 != 0 ? min(4, try reader.number()) : 0
        let bounds = version >= 17 ? (low: try reader.vector(), high: try reader.vector()) : nil
        let layout = SceneModel.Layout(rawValue: UInt32(version >= 15 ? try reader.number() : shared))
        let known = SceneModel.Layout.parts.reduce(into: SceneModel.Layout()) { $0.insert($1.part) }
        guard known.isSuperset(of: layout), layout.contains(.position) || layout.contains(.wide) else { throw Failure.unsupported }
        let bytes = try reader.number()
        total += bytes
        guard bytes % layout.stride == 0, total <= 256 * 1024 * 1024 else { throw Failure.damaged }
        let vertices = try reader.data(bytes), vertexCount = bytes / layout.stride
        let indexBytes = try reader.number(), wide = marks & 1 != 0
        guard indexBytes % (wide ? 12 : 6) == 0, indexBytes <= 256 * 1024 * 1024 else { throw Failure.damaged }
        let stored = try reader.data(indexBytes)
        let indices: [UInt32] = stored.withUnsafeBytes { bytes in
            wide ? (0..<(indexBytes / 4)).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
                : (0..<(indexBytes / 2)).map { UInt32(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self))) }
        }
        guard indices.allSatisfy({ $0 < vertexCount }) else { throw Failure.damaged }
        var mesh = SceneModel.Mesh(materials: materials, layout: layout, vertices: vertices, indices: indices)
        mesh.marks = marks; mesh.channelRows = rows; mesh.bounds = bounds
        if version >= 21 {
            // Second places of the vertices have no use here.
            if try reader.byte() != 0 { _ = try reader.number(); try reader.skip(try reader.number()) }
            if try reader.byte() != 0 {
                let size = try reader.number()
                guard size % 16 == 0, size <= 65_536 * 16 else { throw Failure.damaged }
                mesh.pieces = try (0..<(size / 16)).map { _ in SceneModel.Piece(joint: try reader.number(), order: try reader.signed(), first: try reader.number(), count: try reader.number()) }
                guard mesh.pieces.allSatisfy({ $0.first <= indices.count && $0.count <= indices.count - $0.first }) else { throw Failure.damaged }
            }
        }
        if version >= 23 {
            for _ in 0..<(try reader.count(4096)) {
                try reader.skip(8)
                let mask = try reader.text(), flags = try reader.number()
                let contents = try (0..<(try reader.count(65_536))).map { _ in try reader.number() }, shapes = try (0..<(try reader.count(65_536))).map { _ in try reader.number() }
                mesh.clips.append(SceneModel.Clip(mask: mask, flags: flags, contents: contents.filter(mesh.pieces.indices.contains), shapes: shapes.filter(mesh.pieces.indices.contains)))
            }
        }
        return mesh
    }

    private func variants(_ reader: inout Reader) throws -> SceneModel.Variants {
        var names: [(id: UInt64, name: String, usual: Int)] = [], choices: [[(id: UInt64, name: String)]] = []
        for _ in 0..<(try reader.count(4096)) {
            let id = try reader.long(), name = try reader.text()
            _ = try reader.number()
            names.append((id, name, try reader.short())); _ = try reader.short()
            choices.append(try (0..<(try reader.count(4096))).map { _ in let id = try reader.long(), name = try reader.text(); try reader.skip(20); return (id, name) })
        }
        let pieces = try (0..<(try reader.count(65_536))).map { _ in UInt32(try reader.number()) }
        try reader.skip(try reader.count(1 << 20) * 4)
        return SceneModel.Variants(names: names, choices: choices, pieces: pieces)
    }

    private struct Skeleton {
        var joints: [SceneModel.Joint] = [], limbs = SceneModel.Limbs(), boxes: [(half: SIMD3<Double>, place: double4x4)] = [], orders: [Int]?
    }

    private func skeleton(_ reader: inout Reader, version: Int, end: Int) throws -> Skeleton {
        let count = try reader.number()
        guard (1...1024).contains(count) else { throw Failure.damaged }
        var output = Skeleton()
        for index in 0..<count {
            let name = try reader.text(), kind = try reader.number(), parent = try reader.signed()
            guard parent >= -1, parent < index else { throw Failure.damaged }
            guard try reader.number() == 64 else { throw Failure.unsupported }
            let bind = SceneModel.Pose(try reader.matrix())
            let settings = try? JSONSerialization.jsonObject(with: Data(try reader.text(limit: 65_536).utf8)) as? [String: Any]
            output.joints.append(SceneModel.Joint(name: name, parent: parent, bind: bind, rest: bind, isHelper: kind & 2 != 0, sway: settings.flatMap(SceneJointSway.init), reach: settings.map(SceneModel.Reach.init) ?? .init()))
        }
        // Newer files add goals and the place animations start from. Anything unexpected there leaves the plain skeleton.
        if version >= 2, reader.offset + 2 <= end {
            var extra = reader, whole = output
            if (try? limbs(&extra, version: version, &whole)) != nil, extra.offset <= end { output = whole }
        }
        if output.limbs.chains.isEmpty { for index in output.joints.indices { output.joints[index].isHelper = false } }
        return output
    }

    private func limbs(_ reader: inout Reader, version: Int, _ output: inout Skeleton) throws {
        let count = output.joints.count
        func joint(_ reader: inout Reader) throws -> Int {
            let number = try reader.number()
            guard number < count else { throw Failure.damaged }
            return number
        }
        var goals: [SceneModel.Goal] = []
        for _ in 0..<(try reader.short()) {
            _ = try reader.text()
            let joint = try joint(&reader), kind = try reader.number()
            goals.append(SceneModel.Goal(joint: joint, isPole: kind == 1, rest: SceneModel.Pose(try reader.matrix())))
        }
        if try reader.byte() != 0 {
            for index in 0..<count {
                let old = output.joints[index], rest = SceneModel.Pose(try reader.matrix())
                output.joints[index] = SceneModel.Joint(name: old.name, parent: old.parent, bind: old.bind, rest: rest, isHelper: old.isHelper, sway: old.sway, reach: old.reach)
            }
            for index in goals.indices { goals[index] = SceneModel.Goal(joint: goals[index].joint, isPole: goals[index].isPole, rest: SceneModel.Pose(try reader.matrix())) }
        }
        output.limbs.goals = goals
        for _ in 0..<(try reader.count(4096)) {
            let own = try joint(&reader), weight = try reader.number(), target = try joint(&reader), flags = version >= 4 ? try reader.number() : 0
            let start = flags & 2 != 0 ? try reader.float() : 0, range = flags & 2 != 0 ? try reader.float() : 1
            output.limbs.constraints.append(SceneModel.Constraint(joint: own, weight: weight, target: target, flags: flags, start: start, range: max(1.1920929e-7, range)))
        }
        let known = try reader.short()
        guard known == 0 || known == count else { throw Failure.damaged }
        output.limbs.lengths = try (0..<known).map { _ in try reader.float() }
        output.limbs.ways = try (0..<known).map { _ in
            Dictionary(try (0..<(try reader.short())).map { _ in (try joint(&reader), try reader.vector()) }) { first, _ in first }
        }
        for _ in 0..<(try reader.short()) {
            let first = try joint(&reader)
            try reader.skip(try reader.count(4096) * 4)
            let segments = try (0..<(try reader.short())).map { _ in
                let start = try joint(&reader)
                return SceneModel.Chain.Segment(start: start, branches: try (0..<(try reader.short())).map { _ in
                    let end = try joint(&reader), flags = try reader.number(), longest = try reader.float(), shortest = try reader.float()
                    let joints = try (0..<(try reader.short())).map { _ in try joint(&reader) }
                    guard joints.count >= 2 else { throw Failure.damaged }
                    return SceneModel.Chain.Branch(end: end, flags: flags, longest: longest, shortest: shortest, joints: joints)
                })
            }
            output.limbs.chains.append(SceneModel.Chain(first: first, segments: segments))
        }
        if try reader.byte() != 0 { output.boxes = try (0..<count).map { _ in (try reader.vector(), try reader.matrix()) } }
        if try reader.byte() != 0 { try reader.skip(count * 4) }
        if version >= 3, try reader.byte() != 0 { output.orders = try (0..<count).map { _ in try reader.signed() } }
    }

    private func attachments(_ reader: inout Reader, joints: Int) throws -> [SceneModel.Attachment] {
        let count = try reader.short()
        guard count <= 1024 else { throw Failure.damaged }
        return try (0..<count).map { _ in
            let joint = try reader.short(), name = try reader.text(), transform = try reader.matrix()
            guard joint < joints else { throw Failure.damaged }
            return SceneModel.Attachment(name: name, joint: joint, transform: transform)
        }
    }

    private func morphs(_ reader: inout Reader, _ meshes: inout [SceneModel.Mesh]) throws {
        for index in meshes.indices {
            let count = try reader.short(), marks = meshes[index].marks
            guard count > 0 else { continue }
            guard count <= 256 else { throw Failure.damaged }
            let scale = try reader.float(), points = try reader.number()
            guard points <= 1 << 22 else { throw Failure.damaged }
            func shorts(_ reader: inout Reader) throws -> [Float] {
                let bytes = try reader.data(try reader.number())
                return bytes.withUnsafeBytes { bytes in (0..<bytes.count / 2).map { max(-1, Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))) / 32_767) } }
            }
            let targets = try (0..<count).map { _ -> SceneModel.Morphs.Target in
                try reader.skip(8)
                let name = try reader.text(), places = try shorts(&reader)
                let normals = marks & 0x400 != 0 ? try shorts(&reader) : []
                func three(_ list: [Float]) -> [SIMD3<Float>] { (0..<list.count / 3).map { SIMD3(list[$0 * 3], list[$0 * 3 + 1], list[$0 * 3 + 2]) } }
                let alphas = marks & 0x1000 != 0 ? try shorts(&reader) : []
                var rule: (Int, Int, Double, Double)?
                if marks & 0x2000 != 0 { rule = (try reader.number(), try reader.number(), try reader.float(), try reader.float()) }
                return SceneModel.Morphs.Target(name: name, positions: three(places), normals: three(normals), alphas: alphas,
                                                joint: rule?.1, isAlongAxis: (rule?.0 ?? 0) & 2 != 0, from: rule?.2 ?? 0, to: rule?.3 ?? 1)
            }
            meshes[index].morphs = SceneModel.Morphs(scale: scale, count: points, targets: targets)
        }
    }

    private func animations(_ reader: inout Reader, version: Int, _ skeleton: Skeleton, meshes: Int, end: Int) throws -> [SceneModel.Animation] {
        let count = try reader.number()
        guard count <= 4096 else { throw Failure.damaged }
        var output: [SceneModel.Animation] = []
        while output.count < count {
            // An animation that cannot be read takes the ones after it along, never the ones before.
            guard let animation = try? animation(&reader, version: version, skeleton, meshes: meshes), reader.offset <= end else { break }
            output.append(animation)
        }
        if output.isEmpty, count > 0 { throw Failure.damaged }
        return output
    }

    private func animation(_ reader: inout Reader, version: Int, _ skeleton: Skeleton, meshes: Int) throws -> SceneModel.Animation {
        let id = Int(truncatingIfNeeded: try reader.long()), name = try reader.text(), mode = SceneModel.Animation.Mode(rawValue: try reader.text(limit: 32)) ?? .loop
        let rate = try reader.float(), length = try reader.number(), flags = try reader.number(), joints = skeleton.joints.count
        guard rate > 0, length <= 1 << 20 else { throw Failure.damaged }
        func track(_ reader: inout Reader, _ size: Int) throws -> (isStill: Bool, data: Data) {
            let marks = try reader.number(), bytes = try reader.number()
            guard bytes % size == 0 else { throw Failure.damaged }
            return (marks & 1 != 0, try reader.data(bytes))
        }
        func poses(_ reader: inout Reader) throws -> [SceneModel.Pose] {
            let (isStill, data) = try track(&reader, 36)
            guard !isStill else { return [] }
            var own = Reader(data: data)
            return try (0..<data.count / 36).map { _ in
                let place = try own.vector(), angles = try own.vector(), scale = try own.vector()
                return SceneModel.Pose(angles: angles, translation: place, scale: scale)
            }
        }
        func values(_ reader: inout Reader) throws -> [Float] {
            let (isStill, data) = try track(&reader, 4)
            guard !isStill else { return [] }
            return data.withUnsafeBytes { bytes in (0..<data.count / 4).map { bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) }.map { $0.isFinite ? $0 : 0 } }
        }
        let tracks = try (0..<(try reader.count(1024))).map { index in
            let poses = try poses(&reader)
            return skeleton.joints.indices.contains(index) && skeleton.joints[index].isHelper && !skeleton.limbs.chains.contains { $0.first == index } ? [] : poses
        }
        var output = SceneModel.Animation(id: id, name: name, mode: mode, framesPerSecond: rate, length: length, tracks: tracks)
        output.flags = flags
        if version >= 2 {
            output.goals = try skeleton.limbs.goals.map { _ in try poses(&reader) }
            output.constraints = try skeleton.limbs.constraints.map { _ in try values(&reader) }
        }
        if version >= 3 {
            output.channels = try (0..<(try reader.count(1024))).map { _ in try values(&reader) }
            if try reader.byte() != 0 { output.alphas = try (0..<joints).map { _ in try values(&reader) } }
        }
        if version >= 4, try reader.byte() != 0 {
            for index in 0..<meshes where try reader.number() & 1 != 0 {
                _ = try reader.number()
                for _ in 0..<(try reader.short()) {
                    let target = try reader.short(), bytes = try reader.data(try reader.number())
                    if index == 0 { output.morphs.append((target, bytes.withUnsafeBytes { data in (0..<data.count / 4).map { data.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } })) }
                }
            }
        }
        if version >= 5 { try reader.skip(24) }
        if version >= 6, try reader.byte() != 0 { output.orders = try (0..<joints).map { _ in try values(&reader) } }
        output.end = length
        if flags & 1 != 0 {
            _ = try reader.short()
            let start = try reader.number(), end = try reader.number()
            if flags & 0x401 == 1 { output.start = start; output.end = end }
            _ = try reader.number()
            output.root = try reader.number()
        } else if flags & 0x1F800 != 0 { output.root = try reader.number() }
        output.events = try (0..<(try reader.count(65_536))).map { _ in (try reader.float(), try reader.text(limit: 65_536)) }
        if version >= 7 {
            for _ in 0..<(try reader.count(4096)) {
                let kind = try reader.number()
                _ = try reader.number()
                let data = try reader.data(try reader.number())
                guard kind == 3 else { continue }
                var own = Reader(data: data)
                for _ in 0..<(try own.count(4096)) {
                    let set = try own.number()
                    output.variants.append((set, try (0..<(flags & 12 != 0 ? length : length + 1)).map { _ in UInt16(try own.short()) }))
                }
            }
        }
        return output
    }

    private struct Reader {
        let data: Data
        var offset = 0
        var left: Int { data.count - offset }

        init(data: Data) { self.data = data.startIndex == 0 ? data : Data(data) }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, left >= count else { throw Failure.damaged }
            offset += count
        }
        mutating func data(_ count: Int) throws -> Data {
            let start = offset
            try skip(count)
            return data.subdata(in: start..<offset)
        }
        mutating func byte() throws -> UInt8 {
            try skip(1)
            return data[offset - 1]
        }
        mutating func short() throws -> Int { Int(try byte()) | Int(try byte()) << 8 }
        mutating func number() throws -> Int {
            try skip(4)
            return Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset - 4, as: UInt32.self)) })
        }
        mutating func signed() throws -> Int { Int(Int32(bitPattern: UInt32(try number()))) }
        mutating func long() throws -> UInt64 { UInt64(try number()) | UInt64(try number()) << 32 }
        mutating func count(_ most: Int) throws -> Int {
            let count = try number()
            guard count <= most else { throw Failure.damaged }
            return count
        }
        mutating func float() throws -> Double {
            let value = Float(bitPattern: UInt32(try number()))
            guard value.isFinite, abs(value) < 1e12 else { throw Failure.damaged }
            return Double(value)
        }
        mutating func vector() throws -> SIMD3<Double> { SIMD3(try float(), try float(), try float()) }
        mutating func matrix() throws -> double4x4 {
            let values = try (0..<16).map { _ in try float() }
            return double4x4((0..<4).map { SIMD4(values[$0 * 4], values[$0 * 4 + 1], values[$0 * 4 + 2], values[$0 * 4 + 3]) })
        }
        mutating func text(limit: Int = 4096) throws -> String {
            guard let end = data[offset..<min(data.count, offset + limit + 1)].firstIndex(of: 0) else { throw Failure.damaged }
            defer { offset = end + 1 }
            return String(decoding: data[offset..<end], as: UTF8.self)
        }
        func sectionName() -> String? {
            guard left >= 9 else { return nil }
            let name = String(decoding: data[offset..<(offset + 4)], as: UTF8.self)
            return name.hasPrefix("MD") ? name : nil
        }
        func nextSection() -> Int? {
            ["MDLS", "MDAT", "MDMP", "MDLA", "MDLE"].compactMap { data.range(of: Data(($0 + "000").utf8), in: offset..<data.count)?.lowerBound }.min()
        }
        mutating func section(_ name: String) throws -> Int {
            guard left >= 9, sectionName() == name, let version = Int(String(decoding: data[(offset + 4)..<(offset + 8)], as: UTF8.self)) else { throw Failure.unsupported }
            offset += 9
            return version
        }
    }
}
