import CoreVideo
import EditorCore
import Foundation
import Metal

public enum RenderError: Error, Sendable {
    case metalUnavailable
    case textureCreation(CVReturn)
    case missingSourceFrame
    case commandFailed(String)
}

/// Trasporta un oggetto non `Sendable` dentro una closure. Lecito solo dove, come qui,
/// l'oggetto non viene più modificato dopo la consegna alla GPU.
struct Unchecked<T>: @unchecked Sendable {
    let value: T
}

/// Un livello pronto per la GPU: contenuto, parametri e texture ausiliarie.
struct LayerDraw {
    enum Content {
        case frame(CVPixelBuffer)           // video decodificato
        case texture(any MTLTexture)        // testo, sticker, immagine
    }
    var content: Content
    var uniforms: LayerUniforms
    var cube: (any MTLTexture)?
    var matte: CVPixelBuffer?
}

enum DrawCall {
    case layer(LayerDraw)
    case transition(LayerDraw, LayerDraw, TransitionUniforms)
    case adjustment(LayerUniforms, cube: (any MTLTexture)?)
}

/// Disegna un fotogramma in una sola passata. Non sa nulla di AVFoundation: lo stesso
/// renderer serve anteprima, export, miniature e un eventuale player alternativo.
final class MetalRenderer: @unchecked Sendable {
    static let shared = Result { try MetalRenderer() }

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let layerPipeline: any MTLRenderPipelineState
    private let transitionPipeline: any MTLRenderPipelineState
    /// nil dove la GPU non sa rileggere il pixel già disegnato (possibile nel simulatore):
    /// il livello di regolazione allora non ha effetto, ma tutto il resto funziona.
    private let adjustmentPipeline: (any MTLRenderPipelineState)?
    private let blendPipeline: (any MTLRenderPipelineState)?
    private let cache: CVMetalTextureCache
    /// Texture neutre: Metal richiede che ogni texture dichiarata nello shader sia assegnata.
    private let blank2D: any MTLTexture
    private let blank3D: any MTLTexture

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw RenderError.metalUnavailable
        }
        self.device = device
        self.queue = queue
        let library = try device.makeDefaultLibrary(bundle: .module)

        func pipeline(_ fragment: String, blending: Bool) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = fragment
            d.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
            d.fragmentFunction = library.makeFunction(name: fragment)
            let color = d.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = blending
            if blending {       // alfa premoltiplicato
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        layerPipeline = try pipeline("layer_fragment", blending: true)
        transitionPipeline = try pipeline("transition_fragment", blending: true)
        adjustmentPipeline = try? pipeline("adjustment_fragment", blending: false)
        blendPipeline = try? pipeline("blend_fragment", blending: false)

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { throw RenderError.textureCreation(status) }
        self.cache = cache

        guard let flat = Self.makeTexture2D(device, bgra: [UInt8](repeating: 255, count: 4), width: 1, height: 1),
              let cube = Self.makeCube(device, rgb: [Float](repeating: 0, count: 24), size: 2) else {
            throw RenderError.metalUnavailable
        }
        blank2D = flat
        blank3D = cube
    }

    // MARK: Creazione di texture

    static func makeTexture2D(_ device: any MTLDevice, bgra: [UInt8], width: Int, height: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        bgra.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        return texture
    }

    /// Cubo colore a 16 bit per canale: 8 bit darebbero gradini visibili nei cieli.
    static func makeCube(_ device: any MTLDevice, rgb: [Float], size: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Unorm
        d.width = size
        d.height = size
        d.depth = size
        d.usage = .shaderRead
        guard rgb.count == size * size * size * 3, let texture = device.makeTexture(descriptor: d) else { return nil }
        var data = [UInt16](repeating: .max, count: size * size * size * 4)
        for i in 0..<(size * size * size) {
            for k in 0..<3 { data[i * 4 + k] = UInt16(min(max(rgb[i * 3 + k], 0), 1) * 65_535) }
        }
        data.withUnsafeBytes {
            texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: size * 8, bytesPerImage: size * size * 8)
        }
        return texture
    }

    // MARK: Disegno

    /// `completion` arriva su un thread di Metal, a GPU terminata.
    func render(_ calls: [DrawCall], into output: CVPixelBuffer,
                completion: @escaping @Sendable ((any Error)?) -> Void) throws {
        // Le CVMetalTexture devono vivere finché la GPU non ha finito.
        var retained: [CVMetalTexture] = []
        func texture(_ buffer: CVPixelBuffer, _ format: MTLPixelFormat = .bgra8Unorm) throws -> any MTLTexture {
            var ref: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, buffer, nil, format,
                CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &ref)
            guard let ref, let texture = CVMetalTextureGetTexture(ref) else {
                throw RenderError.textureCreation(status)
            }
            retained.append(ref)
            return texture
        }
        func textures(_ layer: LayerDraw) throws -> (color: any MTLTexture, cube: any MTLTexture, matte: any MTLTexture) {
            let color: any MTLTexture = switch layer.content {
            case .frame(let buffer): try texture(buffer)
            case .texture(let ready): ready
            }
            return (color, layer.cube ?? blank3D, try layer.matte.map { try texture($0, .r8Unorm) } ?? blank2D)
        }

        let pass = MTLRenderPassDescriptor()
        let target = pass.colorAttachments[0]!
        target.texture = try texture(output)
        target.loadAction = .clear
        target.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        target.storeAction = .store

        // Tutte le texture prima di aprire l'encoder: se una manca, non resta nulla a metà.
        let prepared: [(DrawCall, [any MTLTexture])] = try calls.map { call in
            switch call {
            case .layer(let layer):
                let t = try textures(layer)
                return (call, [t.color, t.cube, t.matte])
            case .transition(let a, let b, _):
                let x = try textures(a), y = try textures(b)
                return (call, [x.color, y.color, x.cube, y.cube, x.matte, y.matte])
            case .adjustment(_, let cube):
                return (call, [blank2D, cube ?? blank3D])
            }
        }
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw RenderError.commandFailed("command buffer")
        }

        for (call, textures) in prepared {
            for (i, t) in textures.enumerated() { encoder.setFragmentTexture(t, index: i) }
            func bind<U>(_ value: U, _ index: Int) {
                withUnsafeBytes(of: value) {
                    encoder.setFragmentBytes($0.baseAddress!, length: MemoryLayout<U>.stride, index: index)
                }
            }
            switch call {
            case .layer(let layer):
                // Senza rilettura del pixel il livello si vede comunque, in fusione normale.
                encoder.setRenderPipelineState(layer.uniforms.skin.w > 0.5 ? blendPipeline ?? layerPipeline : layerPipeline)
                bind(layer.uniforms, 0)
            case .transition(let a, let b, let t):
                encoder.setRenderPipelineState(transitionPipeline)
                bind(a.uniforms, 0)
                bind(b.uniforms, 1)
                bind(t, 2)
            case .adjustment(let u, _):
                guard let adjustmentPipeline else { continue }
                encoder.setRenderPipelineState(adjustmentPipeline)
                bind(u, 0)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()

        let keepAlive = Unchecked(value: retained)
        commands.addCompletedHandler { buffer in
            withExtendedLifetime(keepAlive) {
                completion(buffer.status == .error
                    ? RenderError.commandFailed(buffer.error?.localizedDescription ?? "GPU") : nil)
            }
        }
        commands.commit()
    }

    func flushCache() { CVMetalTextureCacheFlush(cache, 0) }
}
