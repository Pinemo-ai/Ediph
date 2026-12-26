import AVFoundation
import CoreVideo
import EditorCore
import Foundation
import VideoToolbox

/// Rallentatore fluido: genera i fotogrammi mancanti seguendo il movimento, una volta sola,
/// in un file a parte. In riproduzione costa quanto un video normale.
public struct SlowMotion: Sendable {
    public enum SlowMotionError: Error, Sendable { case unsupported, notNeeded }

    public init() {}

    /// Dipende dal chip. Nel simulatore non c'è.
    public static var isSupported: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        VTFrameRateConversionConfiguration.isSupported
        #endif
    }

    public func process(_ clip: Clip, url: URL, rate: FrameRate, to target: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> TimeSpan {
        #if targetEnvironment(simulator)
        throw SlowMotionError.unsupported
        #else
        guard Self.isSupported, let span = clip.media?.sourceRange else { throw SlowMotionError.unsupported }
        let wanted = clip.displayedSourceTimes(at: rate)
        let source = try await VideoRewriter.open(url)
        // Dimensione piena se il chip la regge, altrimenti Full HD.
        var chosen: (configuration: VTFrameRateConversionConfiguration, width: Int, height: Int)?
        for limit in [3840, 1920] where chosen == nil {
            let size = VideoRewriter.fit(source.width, source.height, limit: limit)
            if let c = VTFrameRateConversionConfiguration(
                frameWidth: size.width, frameHeight: size.height, usePrecomputedFlow: false,
                qualityPrioritization: .normal, revision: VTFrameRateConversionConfiguration.defaultRevision) {
                chosen = (c, size.width, size.height)
            }
        }
        guard let chosen else { throw SlowMotionError.unsupported }
        let preferred = VideoRewriter.pixelFormat(isHDR: source.isHDR)
        let formats = chosen.configuration.supportedPixelFormats
        guard let format = formats.contains(preferred) ? preferred : formats.first else { throw SlowMotionError.unsupported }

        // Entrambi i gruppi di buffer seguono i requisiti dichiarati dal processore.
        var input: [String: Any] = chosen.configuration.sourcePixelBufferAttributes
        input[kCVPixelBufferPixelFormatTypeKey as String] = Int(format)
        input[kCVPixelBufferWidthKey as String] = chosen.width
        input[kCVPixelBufferHeightKey as String] = chosen.height
        var output: [String: Any] = chosen.configuration.destinationPixelBufferAttributes
        output[kCVPixelBufferPixelFormatTypeKey as String] = Int(format)
        output[kCVPixelBufferWidthKey as String] = chosen.width
        output[kCVPixelBufferHeightKey as String] = chosen.height
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, output as CFDictionary, &pool)
        guard let pool else { throw SlowMotionError.unsupported }

        // Bitrate proporzionale ai fotogrammi che finiranno nel file per ogni secondo di sorgente.
        let density = Double(wanted.count) / max(span.duration.seconds, 0.1) + source.frameRate
        let bitRate = min(Double(chosen.width * chosen.height) * density * 0.2, 120_000_000)
        let (reader, frames) = try VideoRewriter.reader(source, span: span, settings: input)
        let file = try VideoFileWriter(target, source: source, width: chosen.width, height: chosen.height,
                                       bitRate: Int(bitRate), keyFrameInterval: 15)
        let processor = VTFrameProcessor()
        var isOpen = false
        defer { if isOpen { processor.endSession() } }
        var generated = 0
        do {
            try processor.startSession(configuration: chosen.configuration)
            isOpen = true
            try file.start(at: span.start.cmTime)
            var previous: (buffer: CVPixelBuffer, time: MediaTime, look: [UInt8])?
            while let sample = autoreleasepool(invoking: { frames.copyNextSampleBuffer() }) {
                try Task.checkCancellation()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let time = max(MediaTime(CMSampleBufferGetPresentationTimeStamp(sample)), span.start)
                let look = Self.look(buffer)
                if let previous, time > previous.time {
                    // Tra due inquadrature diverse non c'è movimento da ricostruire: verrebbe una fusione deforme.
                    let missing = Self.isCut(previous.look, look)
                        ? [] : InBetween.frames(from: previous.time, to: time, wanted: wanted)
                    // A gruppi di quattro: a 0,1x ne servono decine, e in 4K non starebbero in memoria.
                    for start in stride(from: 0, to: missing.count, by: 4) {
                        let group = Array(missing[start..<min(start + 4, missing.count)])
                        let made = try await Self.generate(group, from: previous.buffer, previous.time, to: buffer, time,
                                                           processor: processor, pool: pool)
                        for (frame, image) in zip(group, made) { try await file.append(image, at: frame.time.cmTime) }
                        generated += group.count
                    }
                }
                try await file.append(buffer, at: time.cmTime)
                previous = (buffer, time, look)
                progress(min(1, (time - span.start).seconds / max(span.duration.seconds, 0.01)))
            }
            if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura video") }
            guard generated > 0 else { throw SlowMotionError.notNeeded }
            // Un fotogramma in più in coda: l'arrotondamento non deve lasciare un buco alla fine.
            try await file.finish(at: (span.end + .init(seconds: 0.05)).cmTime)
        } catch {
            reader.cancelReading()
            file.cancel()
            throw error
        }
        return span
        #endif
    }

    #if !targetEnvironment(simulator)
    private static func generate(_ frames: [InBetween.Frame], from a: CVPixelBuffer, _ start: MediaTime,
                                 to b: CVPixelBuffer, _ end: MediaTime,
                                 processor: VTFrameProcessor, pool: CVPixelBufferPool) async throws -> [CVPixelBuffer] {
        let buffers = try frames.map { _ -> CVPixelBuffer in
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            guard let buffer else { throw RenderError.textureCreation(status) }
            CVBufferPropagateAttachments(a, buffer)        // spazio colore della ripresa
            return buffer
        }
        // Tipi facoltativi espliciti: il codice vale sia che l'inizializzatore possa fallire sia che non possa.
        let first: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: a, presentationTimeStamp: start.cmTime)
        let second: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: b, presentationTimeStamp: end.cmTime)
        let targets: [VTFrameProcessorFrame?] = zip(buffers, frames).map {
            VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: $1.time.cmTime)
        }
        guard let first, let second,
              let parameters = VTFrameRateConversionParameters(
                sourceFrame: first, nextFrame: second, opticalFlow: nil, interpolationPhase: frames.map { Float($0.phase) },
                submissionMode: .random, destinationFrames: targets.compactMap { $0 }) else {
            throw SlowMotionError.unsupported
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            processor.process(parameters: parameters) { _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        return buffers
    }

    /// Miniatura 16x9 della luminosità: basta a riconoscere uno stacco.
    private static func look(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return [] }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        // A 10 bit ogni campione occupa due byte, con la parte alta nel secondo.
        let isWide = CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        return (0..<144).map { i in
            let x = (i % 16 * 2 + 1) * width / 32, y = (i / 16 * 2 + 1) * height / 18
            return bytes[y * stride + (isWide ? min(x * 2 + 1, stride - 1) : x)]
        }
    }

    private static func isCut(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } / a.count > 40
    }
    #endif
}
