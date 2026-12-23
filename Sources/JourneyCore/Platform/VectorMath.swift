#if !canImport(Accelerate)
// The three Accelerate (vDSP) calls the core makes, as plain loops where Accelerate is missing.
// Same arguments and results; only the order of float additions may differ.

typealias vDSP_Length = UInt
typealias vDSP_Stride = Int

/// Sum of (A[i] - B[i])².
func vDSP_distancesq(_ a: UnsafePointer<Float>, _ strideA: vDSP_Stride, _ b: UnsafePointer<Float>, _ strideB: vDSP_Stride,
                     _ result: UnsafeMutablePointer<Float>, _ count: vDSP_Length) {
    var sum: Float = 0
    for index in 0..<Int(count) {
        let difference = a[index * strideA] - b[index * strideB]
        sum += difference * difference
    }
    result.pointee = sum
}

/// Sum of A[i]².
func vDSP_svesq(_ a: UnsafePointer<Float>, _ strideA: vDSP_Stride, _ result: UnsafeMutablePointer<Float>, _ count: vDSP_Length) {
    var sum: Float = 0
    for index in 0..<Int(count) { sum += a[index * strideA] * a[index * strideA] }
    result.pointee = sum
}

/// C (m × n) = A (m × p) · B (p × n), row-major.
func vDSP_mmul(_ a: UnsafePointer<Float>, _ strideA: vDSP_Stride, _ b: UnsafePointer<Float>, _ strideB: vDSP_Stride,
               _ c: UnsafeMutablePointer<Float>, _ strideC: vDSP_Stride, _ m: vDSP_Length, _ n: vDSP_Length, _ p: vDSP_Length) {
    let rows = Int(m), columns = Int(n), inner = Int(p)
    for row in 0..<rows {
        for column in 0..<columns {
            var sum: Float = 0
            for k in 0..<inner { sum += a[(row * inner + k) * strideA] * b[(k * columns + column) * strideB] }
            c[(row * columns + column) * strideC] = sum
        }
    }
}
#endif
