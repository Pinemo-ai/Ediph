import AVFoundation
import CoreVideo
import EditorCore
import Foundation
import VideoToolbox

/// Aumento della risoluzione con il modello di sistema: ricostruisce i dettagli invece di ingrandire i pixel.
public struct Upscaler: Sendable {
    public enum UpscalerError: Error, Sendable { case unsupported, alreadyLarge }
    public init() {}

    public static var isSupported: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        VTSuperResolutionScalerConfiguration.isSupported
        #endif
    }

    /// `status` riceve la fase in corso: la prima volta il sistema può dover scaricare il modello.
    public func process(_ url: URL, span: TimeSpan, to target: URL, status: @escaping @Sendable (String) -> Void,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> TimeSpan {
        #if targetEnvironment(simulator)
        throw UpscalerError.unsupported
        #else
        guard Self.isSupported else { throw UpscalerError.unsupported }
        let source = try await VideoRewriter.open(url)
        guard max(source.width, source.height) <= 1920 else { throw UpscalerError.alreadyLarge }
        // Il fattore più grande che resta entro il 4K; se il chip rifiuta quella misura si prova il successivo.
        var chosen: (configuration: VTSuperResolutionScalerConfiguration, factor: Int)?
        for factor in VTSuperResolutionScalerConfiguration.supportedScaleFactors.sorted(by: >)
        where chosen == nil && max(source.width, source.height) * factor <= 4096 {
            if let c = VTSuperResolutionScalerConfiguration(
                frameWidth: source.width, frameHeight: source.height, scaleFactor: factor, inputType: .video,
                usePrecomputedFlow: false, qualityPrioritization: .normal,
                revision: VTSuperResolutionScalerConfiguration.defaultRevision) { chosen = (c, factor) }
        }
        guard let chosen else { throw UpscalerError.unsupported }
        if chosen.configuration.configurationModelStatus != .ready {
            status("Scaricamento del modello")
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                chosen.configuration.downloadConfigurationModel { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }
        status("Aumento della risoluzione")
        let width = source.width * chosen.factor, height = source.height * chosen.factor
        let preferred = VideoRewriter.pixelFormat(isHDR: source.isHDR), formats = chosen.configuration.supportedPixelFormats
        guard let format = formats.contains(preferred) ? preferred : formats.first else { throw UpscalerError.unsupported }
        var input: [String: Any] = chosen.configuration.sourcePixelBufferAttributes
        input[kCVPixelBufferPixelFormatTypeKey as String] = Int(format)
        input[kCVPixelBufferWidthKey as String] = source.width
        input[kCVPixelBufferHeightKey as String] = source.height
        var output: [String: Any] = chosen.configuration.destinationPixelBufferAttributes
        output[kCVPixelBufferPixelFormatTypeKey as String] = Int(format)
        output[kCVPixelBufferWidthKey as String] = width
        output[kCVPixelBufferHeightKey as String] = height
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, output as CFDictionary, &pool)
        guard let pool else { throw UpscalerError.unsupported }

        let (reader, frames) = try VideoRewriter.reader(source, span: span, settings: input)
        let bitRate = min(Double(width * height) * source.frameRate * 0.12, 80_000_000)
        let file = try VideoFileWriter(target, source: source, width: width, height: height, bitRate: Int(bitRate), keyFrameInterval: 15)
        let processor = VTFrameProcessor()
        var isOpen = false
        defer { if isOpen { processor.endSession() } }
        do {
            try processor.startSession(configuration: chosen.configuration)
            isOpen = true
            try file.start(at: span.start.cmTime)
            var previous: (source: VTFrameProcessorFrame, result: VTFrameProcessorFrame)?
            while let sample = autoreleasepool(invoking: { frames.copyNextSampleBuffer() }) {
                try Task.checkCancellation()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let time = max(MediaTime(CMSampleBufferGetPresentationTimeStamp(sample)), span.start).cmTime
                var made: CVPixelBuffer?
                let code = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
                guard let made else { throw RenderError.textureCreation(code) }
                CVBufferPropagateAttachments(buffer, made)
                let here: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time)
                let there: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: made, presentationTimeStamp: time)
                // Il fotogramma precedente dà continuità: i dettagli ricostruiti non sfarfallano.
                guard let here, let there, let parameters = VTSuperResolutionScalerParameters(
                    sourceFrame: here, previousFrame: previous?.source, previousOutputFrame: previous?.result, opticalFlow: nil,
                    submissionMode: previous == nil ? .random : .sequential, destinationFrame: there) else { throw UpscalerError.unsupported }
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                    processor.process(parameters: parameters) { _, error in
                        if let error { done.resume(throwing: error) } else { done.resume() }
                    }
                }
                try await file.append(made, at: time)
                previous = (here, there)
                progress(min(1, (time.seconds - span.start.seconds) / max(span.duration.seconds, 0.01)))
            }
            if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura video") }
            try await file.finish(at: (span.end + .init(seconds: 0.05)).cmTime)
        } catch {
            reader.cancelReading()
            file.cancel()
            throw error
        }
        return span
        #endif
    }
}
