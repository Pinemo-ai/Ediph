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

/// Livello pronto per la GPU.
enum DrawCall {
    case layer(CVPixelBuffer, LayerUniforms)
    case transition(CVPixelBuffer, LayerUniforms, CVPixelBuffer, LayerUniforms, TransitionUniforms)
    case adjustment(LayerUniforms)
}

/// Disegna un fotogramma in una sola passata. Non sa nulla di AVFoundation: lo stesso
/// renderer serve anteprima, export, miniature e un eventuale player alternativo.
final class MetalRenderer: @unchecked Sendable {
    static let shared = Result { try MetalRenderer() }

    private let queue: any MTLCommandQueue
    private let layerPipeline: any MTLRenderPipelineState
    private let transitionPipeline: any MTLRenderPipelineState
    /// nil dove la GPU non sa rileggere il pixel già disegnato (possibile nel simulatore):
    /// il livello di regolazione allora non ha effetto, ma tutto il resto funziona.
    private let adjustmentPipeline: (any MTLRenderPipelineState)?
    private let cache: CVMetalTextureCache

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw RenderError.metalUnavailable
        }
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

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { throw RenderError.textureCreation(status) }
        self.cache = cache
    }

    /// `completion` arriva su un thread di Metal, a GPU terminata.
    func render(_ calls: [DrawCall], into output: CVPixelBuffer,
                completion: @escaping @Sendable ((any Error)?) -> Void) throws {
        // Le CVMetalTexture devono vivere finché la GPU non ha finito.
        var retained: [CVMetalTexture] = []
        func texture(_ buffer: CVPixelBuffer) throws -> any MTLTexture {
            var ref: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, buffer, nil, .bgra8Unorm,
                CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &ref)
            guard let ref, let texture = CVMetalTextureGetTexture(ref) else {
                throw RenderError.textureCreation(status)
            }
            retained.append(ref)
            return texture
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
            case .layer(let b, _): (call, [try texture(b)])
            case .transition(let a, _, let b, _, _): (call, [try texture(a), try texture(b)])
            case .adjustment: (call, [])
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
            case .layer(_, let u):
                encoder.setRenderPipelineState(layerPipeline)
                bind(u, 0)
            case .transition(_, let a, _, let b, let t):
                encoder.setRenderPipelineState(transitionPipeline)
                bind(a, 0)
                bind(b, 1)
                bind(t, 2)
            case .adjustment(let u):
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
