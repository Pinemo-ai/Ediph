import AVFoundation
import CoreVideo
import EditorCore
import Foundation
import Metal

extension MediaTime {
    public var cmTime: CMTime { CMTime(value: ticks, timescale: Self.timescale) }

    public init(_ time: CMTime) {
        let t = CMTimeConvertScale(time, timescale: Self.timescale, method: .default)
        self.init(ticks: t.isNumeric ? t.value : 0)
    }
}

extension TimeSpan {
    public var cmTimeRange: CMTimeRange { CMTimeRange(start: start.cmTime, duration: duration.cmTime) }
}

/// Dove trovare i fotogrammi di una clip e come sono orientati.
public struct VideoSource: Sendable, Hashable {
    var trackID: CMPersistentTrackID
    var size: Vec2
    var preferred: Affine
}

/// Istruzione immutabile: contiene tutto ciò che serve a disegnare un segmento, quindi
/// il compositor non legge mai lo stato dell'app da un altro thread.
final class EditorInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let segment: RenderSegment
    let sources: [Clip.ID: VideoSource]
    let canvasSize: Vec2
    /// Cartella del progetto e file citati: servono per immagini e LUT.
    let root: URL
    let media: [UUID: MediaAsset]

    init(segment: RenderSegment, sources: [Clip.ID: VideoSource], canvasSize: Vec2, root: URL, media: [UUID: MediaAsset]) {
        self.root = root
        self.media = media
        self.segment = segment
        self.canvasSize = canvasSize
        timeRange = segment.span.cmTimeRange
        let used = segment.items.flatMap(\.clips).compactMap { clip in sources[clip.id].map { (clip.id, $0) } }
        self.sources = Dictionary(used, uniquingKeysWith: { a, _ in a })
        // Solo le tracce che servono qui: AVFoundation non decodifica le altre.
        requiredSourceTrackIDs = Set(used.map(\.1.trackID)).sorted().map { NSNumber(value: $0) }
    }
}

/// Punto di contatto tra AVFoundation (che decodifica e detta il ritmo) e Metal.
final class EditorCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    // BGRA è adatto a SDR. Per HDR: 64RGBAHalf qui, .rgba16Float nel renderer,
    // `supportsHDRSourceFrames = true` e primarie BT.2020 nella composizione.
    private static let attributes: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
    ]
    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.attributes }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.attributes }

    // Coda seriale dedicata: qui si può attendere un semaforo senza bloccare
    // il pool di thread di Swift Concurrency.
    private let queue = DispatchQueue(label: "editor.compositor", qos: .userInteractive)
    private let inFlight = DispatchSemaphore(value: 3)
    private let lock = NSLock()
    private var generation = 0

    private var currentGeneration: Int { lock.withLock { generation } }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let ticket = currentGeneration
        queue.async { [self] in
            // Durante lo scrubbing le richieste superate si scartano prima di costare GPU.
            guard ticket == currentGeneration else { return request.finishCancelledRequest() }
            autoreleasepool { draw(request) }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        lock.withLock { generation += 1 }
    }

    private func draw(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? EditorInstruction,
              let output = request.renderContext.newPixelBuffer() else {
            return request.finish(with: RenderError.commandFailed("render context"))
        }
        inFlight.wait()
        do {
            let renderer = try MetalRenderer.shared.get()
            let calls = try Self.drawCalls(instruction, device: renderer.device, at: MediaTime(request.compositionTime)) {
                request.sourceFrame(byTrackID: $0)
            }
            let frame = Unchecked(value: output)
            try renderer.render(calls, into: output) { [inFlight] error in
                inFlight.signal()
                if let error {
                    request.finish(with: error)
                } else {
                    request.finish(withComposedVideoFrame: frame.value)
                }
            }
        } catch {
            inFlight.signal()
            request.finish(with: error)
        }
    }

    /// Traduce il segmento in chiamate di disegno, valutando i keyframe all'istante `time`.
    static func drawCalls(_ instruction: EditorInstruction, device: any MTLDevice, at time: MediaTime,
                          frame: (CMPersistentTrackID) -> CVPixelBuffer?) throws -> [DrawCall] {
        let resources = LayerResources.shared
        let canvas = instruction.canvasSize

        func cube(_ clip: Clip) -> (any MTLTexture)? {
            clip.cubeRecipe.flatMap { resources.cube($0, root: instruction.root, device: device) }
        }

        func layer(_ clip: Clip) throws -> LayerDraw? {
            var preferred = Affine.identity, motion = LayerMotion(), native = false
            let content: LayerDraw.Content, size: Vec2
            var matte: CVPixelBuffer?

            switch clip.content {
            case .adjustment:
                return nil
            case .text, .sticker:
                var state = clip.textState(at: time)
                if case .sticker(let name) = clip.content {
                    var style = TextStyle()
                    style.size = 0.25
                    style.hasShadow = false
                    state = (TextFrame(string: name, visibleCharacters: name.count, highlightedWord: nil, style: style), .init())
                }
                guard let state, let picture = resources.text(state.frame, canvasWidth: canvas.x, device: device) else { return nil }
                motion = state.motion
                native = true
                content = .texture(picture.texture)
                size = picture.size
            case .media(let reference):
                if let source = instruction.sources[clip.id] {
                    guard let buffer = frame(source.trackID) else { throw RenderError.missingSourceFrame }
                    content = .frame(buffer)
                    size = source.size
                    preferred = source.preferred
                    if clip.effect(.removeBackground) != nil { matte = resources.personMatte(buffer) }
                } else {
                    guard let asset = instruction.media[reference.assetID], asset.kind == .image,
                          let picture = resources.image(at: instruction.root.appendingPathComponent(asset.relativePath),
                                                        device: device) else { return nil }
                    content = .texture(picture.texture)
                    size = picture.size
                }
            }
            guard let matrix = clip.canvasToSourceUV(at: time, sourceSize: size, preferred: preferred, canvasSize: canvas,
                                                     native: native, motion: motion) else { return nil }
            let opacity = min(max(clip.opacity.value(at: time - clip.start) * motion.opacity, 0), 1)
            let colors = cube(clip)
            return LayerDraw(
                content: content,
                uniforms: .init(clip: clip, at: time, matrix: matrix, opacity: opacity, aspect: size.x / max(size.y, 1),
                                hasCube: colors != nil, hasMatte: matte != nil),
                cube: colors, matte: matte)
        }

        return try instruction.segment.items.compactMap { item in
            switch item {
            case .layer(let clip):
                return try layer(clip).map { .layer($0) }
            case .adjustment(let clip):
                let opacity = min(max(clip.opacity.value(at: time - clip.start), 0), 1)
                let colors = cube(clip)
                return .adjustment(.init(clip: clip, at: time, matrix: .identity, opacity: opacity, aspect: canvas.x / canvas.y,
                                         hasCube: colors != nil, hasMatte: false), cube: colors)
            case .transition(let from, let to, let transition):
                guard let a = try layer(from), let b = try layer(to) else {
                    return try (layer(to) ?? layer(from)).map { .layer($0) }
                }
                let progress = Double((time - to.start).ticks) / Double(transition.duration.ticks)
                return .transition(a, b, .init(transition, progress: progress, time: time.seconds, aspect: canvas.x / canvas.y))
            }
        }
    }
}
