import EditorCore
import simd

// Copia in Swift delle strutture di Shaders.metal (stesso ordine, stessi tipi).

struct LayerUniforms {
    var canvasToUV: simd_float3x3
    var lift: SIMD4<Float>
    var gammaRGB: SIMD4<Float>
    var gain: SIMD4<Float>
    var tone: SIMD4<Float>
    var options: SIMD4<Float>

    init(matrix m: Affine, grade g: ColorGrade, opacity: Double) {
        canvasToUV = simd_float3x3(
            SIMD3<Float>(Float(m.a), Float(m.b), 0),
            SIMD3<Float>(Float(m.c), Float(m.d), 0),
            SIMD3<Float>(Float(m.tx), Float(m.ty), 1))
        func rgb(_ v: [Double]) -> SIMD4<Float> { .init(Float(v[0]), Float(v[1]), Float(v[2]), 0) }
        lift = rgb(g.lift)
        gammaRGB = rgb(g.gamma)
        gain = rgb(g.gain)
        tone = .init(Float(g.exposure), Float(g.contrast), Float(g.saturation), Float(g.temperature))
        options = .init(Float(opacity), 0, 0, 0)
    }
}

struct TransitionUniforms {
    var params: SIMD4<Float>
    var kind: SIMD4<UInt32>

    init(_ transition: Transition, progress: Double, time: Double, aspect: Double) {
        params = .init(Float(progress), Float(time), Float(aspect), 0)
        let index: UInt32 = switch transition.kind {
        case .dissolve: 0
        case .zoomBlur: 1
        case .glitch: 2
        case .slide: 3
        }
        kind = .init(index, 0, 0, 0)
    }
}
