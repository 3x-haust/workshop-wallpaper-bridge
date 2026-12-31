import simd

/// Numbers as the graphics card takes them.
extension SIMD3<Double> {
    var floats: [Float] { [Float(x), Float(y), Float(z)] }
}

extension SIMD4<Double> {
    var floats: [Float] { [Float(x), Float(y), Float(z), Float(w)] }
}

extension double4x4 {
    var floats: [Float] { columns.0.floats + columns.1.floats + columns.2.floats + columns.3.floats }
}
