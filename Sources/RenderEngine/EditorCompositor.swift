import AVFoundation
import CoreVideo
import EditorCore
import Foundation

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

    init(segment: RenderSegment, sources: [Clip.ID: VideoSource], canvasSize: Vec2) {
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
            let calls = try Self.drawCalls(instruction, at: MediaTime(request.compositionTime)) {
                request.sourceFrame(byTrackID: $0)
            }
            let frame = Unchecked(value: output)
            try MetalRenderer.shared.get().render(calls, into: output) { [inFlight] error in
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
    static func drawCalls(_ instruction: EditorInstruction, at time: MediaTime,
                          frame: (CMPersistentTrackID) -> CVPixelBuffer?) throws -> [DrawCall] {
        func layer(_ clip: Clip) throws -> (CVPixelBuffer, LayerUniforms)? {
            // Testo e sticker arriveranno qui come texture generate; per ora si saltano.
            guard let source = instruction.sources[clip.id] else { return nil }
            guard let buffer = frame(source.trackID) else { throw RenderError.missingSourceFrame }
            guard let matrix = clip.canvasToSourceUV(at: time, sourceSize: source.size, preferred: source.preferred,
                                                     canvasSize: instruction.canvasSize) else { return nil }
            let opacity = min(max(clip.opacity.value(at: time - clip.start), 0), 1)
            return (buffer, LayerUniforms(matrix: matrix, grade: clip.colorGrade(at: time), opacity: opacity))
        }
        return try instruction.segment.items.compactMap { item in
            switch item {
            case .layer(let clip):
                return try layer(clip).map { .layer($0.0, $0.1) }
            case .adjustment(let clip):
                let opacity = min(max(clip.opacity.value(at: time - clip.start), 0), 1)
                return .adjustment(.init(matrix: .identity, grade: clip.colorGrade(at: time), opacity: opacity))
            case .transition(let from, let to, let transition):
                guard let a = try layer(from), let b = try layer(to) else {
                    return try (layer(to) ?? layer(from)).map { .layer($0.0, $0.1) }
                }
                let progress = Double((time - to.start).ticks) / Double(transition.duration.ticks)
                return .transition(a.0, a.1, b.0, b.1, .init(
                    transition, progress: progress, time: time.seconds,
                    aspect: instruction.canvasSize.x / instruction.canvasSize.y))
            }
        }
    }
}
