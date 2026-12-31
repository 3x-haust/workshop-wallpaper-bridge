import Foundation
import simd

/// Simplex noise after Perlin and Gustavson: even in every direction, between about -1 and 1, and the same for the same place.
enum SceneEngineNoise {
    /// Perlin's shuffled numbers, twice, so sums need no wrapping.
    private static let order: [Int] = {
        let numbers = [
            151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225, 140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148,
            247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32, 57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175,
            74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122, 60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54,
            65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169, 200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64,
            52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212, 207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213,
            119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9, 129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104,
            218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241, 81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157,
            184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93, 222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180
        ]
        return numbers + numbers
    }()
    private static let ways: [SIMD3<Double>] = [
        SIMD3(1, 1, 0), SIMD3(-1, 1, 0), SIMD3(1, -1, 0), SIMD3(-1, -1, 0), SIMD3(1, 0, 1), SIMD3(-1, 0, 1),
        SIMD3(1, 0, -1), SIMD3(-1, 0, -1), SIMD3(0, 1, 1), SIMD3(0, -1, 1), SIMD3(0, 1, -1), SIMD3(0, -1, -1)
    ]

    private static func hash(_ value: Int) -> Int { order[value & 255] }
    private static func isUsable(_ value: Double) -> Bool { abs(value) < 1e12 }

    static func value(_ x: Double) -> Double {
        guard isUsable(x) else { return 0 }
        let whole = x.rounded(.down), cell = Int(whole), part = x - whole
        func corner(_ index: Int, _ away: Double) -> Double {
            let number = hash(index), slope = Double(1 + number & 7) * (number & 8 != 0 ? -1 : 1), near = 1 - away * away
            return near * near * near * near * slope * away
        }
        return 0.395 * (corner(cell, part) + corner(cell + 1, part - 1))
    }

    static func value(_ point: SIMD2<Double>) -> Double {
        guard isUsable(point.x), isUsable(point.y) else { return 0 }
        let skew = 0.5 * (3.0.squareRoot() - 1), back = (3 - 3.0.squareRoot()) / 6
        let cell = (point + point.sum() * skew).rounded(.down), first = point - (cell - cell.sum() * back)
        let step = first.x > first.y ? SIMD2(1.0, 0) : SIMD2(0, 1.0), i = Int(cell.x), j = Int(cell.y)
        func corner(_ away: SIMD2<Double>, _ di: Int, _ dj: Int) -> Double {
            let near = 0.5 - simd_length_squared(away)
            guard near > 0 else { return 0 }
            let number = hash(i + di + hash(j + dj)) & 63, u = number < 4 ? away.x : away.y, v = number < 4 ? away.y : away.x
            return near * near * near * near * ((number & 1 != 0 ? -u : u) + (number & 2 != 0 ? -2 * v : 2 * v))
        }
        return 45.23065 * (corner(first, 0, 0) + corner(first - step + back, Int(step.x), Int(step.y)) + corner(first - 1 + 2 * back, 1, 1))
    }

    static func value(_ point: SIMD3<Double>) -> Double {
        guard isUsable(point.x), isUsable(point.y), isUsable(point.z) else { return 0 }
        let cell = (point + point.sum() / 3).rounded(.down), first = point - (cell - cell.sum() / 6)
        let i = Int(cell.x) & 255, j = Int(cell.y) & 255, k = Int(cell.z) & 255
        // Which edges lead through the corner this place is in.
        let a: SIMD3<Int>, b: SIMD3<Int>
        if first.x >= first.y {
            if first.y >= first.z { a = SIMD3(1, 0, 0); b = SIMD3(1, 1, 0) } else if first.x >= first.z { a = SIMD3(1, 0, 0); b = SIMD3(1, 0, 1) } else { a = SIMD3(0, 0, 1); b = SIMD3(1, 0, 1) }
        } else if first.y < first.z { a = SIMD3(0, 0, 1); b = SIMD3(0, 1, 1) } else if first.x < first.z { a = SIMD3(0, 1, 0); b = SIMD3(0, 1, 1) } else { a = SIMD3(0, 1, 0); b = SIMD3(1, 1, 0) }
        return order.withUnsafeBufferPointer { order in
            func corner(_ step: SIMD3<Int>, _ shift: Double) -> Double {
                let away = first - SIMD3(Double(step.x), Double(step.y), Double(step.z)) + shift, near = 0.6 - simd_length_squared(away)
                guard near > 0 else { return 0 }
                return near * near * near * near * simd_dot(ways[order[i + step.x + order[j + step.y + order[k + step.z]]] % 12], away)
            }
            return 32 * (corner(.zero, 0) + corner(a, 1.0 / 6) + corner(b, 1.0 / 3) + corner(SIMD3(1, 1, 1), 0.5))
        }
    }

    /// Finer and fainter layers on top of each other, still between -1 and 1.
    private static func layered(_ octaves: Int, _ layer: (Double) -> Double) -> Double {
        var sum = 0.0, share = 1.0, whole = 0.0, scale = 1.0
        for _ in 0..<max(1, octaves) {
            sum += layer(scale) * share
            whole += share; share *= 0.5; scale *= 2
        }
        return sum / whole
    }
    static func layered(_ x: Double, _ octaves: Int) -> Double { layered(octaves) { value(x * $0) } }
    static func layered(_ point: SIMD2<Double>, _ octaves: Int) -> Double { layered(octaves) { value(point * $0) } }
}
