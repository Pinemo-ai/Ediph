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
    var fx: SIMD4<Float>
    var fx2: SIMD4<Float>
    var mask: SIMD4<Float>
    var mask2: SIMD4<Float>
    var fx3: SIMD4<Float>
    var fx4: SIMD4<Float>
    var fx5: SIMD4<Float>
    var fx6: SIMD4<Float>
    var key: SIMD4<Float>
    var key2: SIMD4<Float>
    var pick: SIMD4<Float>
    var skin: SIMD4<Float>

    /// `aspect`: larghezza/altezza del sorgente, per effetti che devono restare rotondi.
    init(clip: Clip, at time: MediaTime, matrix m: Affine, opacity: Double, aspect: Double,
         hasCube: Bool, hasMatte: Bool) {
        canvasToUV = simd_float3x3(
            SIMD3<Float>(Float(m.a), Float(m.b), 0),
            SIMD3<Float>(Float(m.c), Float(m.d), 0),
            SIMD3<Float>(Float(m.tx), Float(m.ty), 1))
        let g = clip.colorGrade(at: time)
        func rgb(_ v: [Double]) -> SIMD4<Float> { .init(Float(v[0]), Float(v[1]), Float(v[2]), 0) }
        func fxValue(_ kind: Effect.Kind) -> Float { Float(clip.value(kind, at: time)) }
        func maskValue(_ key: String, _ fallback: Double) -> Float {
            Float(clip.value(.mask, key, default: fallback, at: time))
        }
        lift = rgb(g.lift)
        gammaRGB = rgb(g.gamma)
        gain = rgb(g.gain)
        tone = .init(Float(g.exposure), Float(g.contrast), Float(g.saturation), Float(g.temperature))
        // Il tempo riparte ogni minuto: in virgola mobile a 32 bit resta preciso.
        let seconds = Float(time.seconds.truncatingRemainder(dividingBy: 60))
        options = .init(Float(opacity), hasCube ? 1 : 0, hasMatte ? 1 : 0, seconds)
        fx = .init(fxValue(.vignette), fxValue(.grain), fxValue(.rgbSplit), fxValue(.pixelate))
        let shape: Float = clip.effect(.mask) == nil ? 0 : maskValue("shape", 2)
        fx2 = .init(fxValue(.blur), fxValue(.sharpen), Float(aspect), shape)
        mask = .init(maskValue("x", 0.5), maskValue("y", 0.5), maskValue("w", 0.35), maskValue("h", 0.35))
        mask2 = .init(maskValue("feather", 0.1), maskValue("invert", 0), maskValue("rotation", 0), 0)
        fx3 = .init(fxValue(.vhs), fxValue(.halftone), fxValue(.glow), fxValue(.lightLeak))
        fx4 = .init(fxValue(.kaleidoscope), fxValue(.mirror), fxValue(.lens), fxValue(.wave))
        fx5 = .init(fxValue(.neon), fxValue(.posterize), fxValue(.thermal), fxValue(.oldFilm))
        fx6 = .init(fxValue(.zoom), fxValue(.shake), fxValue(.strobe), fxValue(.miniature))
        func other(_ kind: Effect.Kind, _ key: String, _ fallback: Double) -> Float {
            clip.effect(kind) == nil ? 0 : Float(clip.value(kind, key, default: fallback, at: time))
        }
        key = .init(other(.chromaKey, "r", 0), other(.chromaKey, "g", 0.8), other(.chromaKey, "b", 0.2), other(.chromaKey, "tolerance", 0.35))
        key2 = .init(other(.chromaKey, "soft", 0.15), other(.chromaKey, "spill", 0.8), fxValue(.crt), fxValue(.duotone))
        pick = .init(other(.oneColor, "hue", 0), other(.oneColor, "width", 0.06), other(.oneColor, "amount", 1), fxValue(.water))
        let blend = clip.blend.flatMap { BlendMode.allCases.firstIndex(of: $0) } ?? 0
        skin = .init(other(.retouch, "smooth", 0.5), other(.retouch, "light", 0.2), other(.retouch, "warmth", 0), Float(blend))
    }
}

struct TransitionUniforms {
    var params: SIMD4<Float>
    var kind: SIMD4<UInt32>

    init(_ transition: Transition, progress: Double, time: Double, aspect: Double) {
        params = .init(Float(progress), Float(time), Float(aspect), 0)
        let index = UInt32(Transition.Kind.allCases.firstIndex(of: transition.kind) ?? 0)
        kind = .init(index, 0, 0, 0)
    }
}
