import AVFoundation
import CoreVideo
import EditorCore
import Foundation
import VideoToolbox

/// Lettura e scrittura di fotogrammi, comune a copie leggere e rallentatore.
enum VideoRewriter {
    struct Source {
        let asset: AVURLAsset           // va tenuto vivo: la traccia lo cita con un riferimento debole
        let track: AVAssetTrack
        let width: Int, height: Int
        let transform: CGAffineTransform
        let frameRate: Double
        let isHDR: Bool
    }

    static func open(_ url: URL) async throws -> Source {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw BuildError.missingTrack("video") }
        let (size, transform, rate, characteristics) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics)
        return .init(asset: asset, track: track, width: Int(size.width), height: Int(size.height), transform: transform,
                     frameRate: rate > 0 ? Double(rate) : 30, isHDR: characteristics.contains(.containsHDRVideo))
    }

    /// Le riprese HDR restano a 10 bit: a 8 bit i cieli mostrerebbero le bande.
    static func pixelFormat(isHDR: Bool) -> OSType {
        isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    static func reader(_ source: Source, span: TimeSpan?, settings: [String: Any]) throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: source.asset)
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        if let span { reader.timeRange = span.cmTimeRange }
        guard reader.startReading() else { throw reader.error ?? RenderError.commandFailed("lettura video") }
        return (reader, output)
    }

    /// Riduce entro `limit` pixel di lato lungo, con dimensioni pari.
    static func fit(_ width: Int, _ height: Int, limit: Int) -> (width: Int, height: Int) {
        let k = min(1, Double(limit) / Double(max(width, height)))
        func even(_ v: Int) -> Int { max(2, Int((Double(v) * k / 2).rounded()) * 2) }
        return (even(width), even(height))
    }

    /// Copia leggera per l'anteprima: piccola e con fotogrammi chiave ravvicinati, così lo scorrimento risponde subito.
    static func proxy(of url: URL, to target: URL, progress: @Sendable (Double) -> Void) async throws {
        let source = try await open(url)
        let duration = try await source.asset.load(.duration)
        let size = fit(source.width, source.height, limit: 1280)
        let (reader, output) = try reader(source, span: nil, settings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(pixelFormat(isHDR: source.isHDR)),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ])
        let file = try VideoFileWriter(target, source: source, width: size.width, height: size.height,
                                       bitRate: 6_000_000, keyFrameInterval: 10)
        try file.start(at: .zero)
        do {
            while let sample = autoreleasepool(invoking: { output.copyNextSampleBuffer() }) {
                try Task.checkCancellation()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                try await file.append(buffer, at: time)
                progress(min(1, time.seconds / max(duration.seconds, 0.1)))
            }
            if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura video") }
            try await file.finish(at: duration)
        } catch {
            reader.cancelReading()
            file.cancel()
            throw error
        }
    }
}

/// Scrive un file HEVC un fotogramma alla volta.
final class VideoFileWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let url: URL
    private var last: CMTime?

    init(_ url: URL, source: VideoRewriter.Source, width: Int, height: Int, bitRate: Int, keyFrameInterval: Int) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: keyFrameInterval,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if source.isHDR { compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        // La rotazione di ripresa resta identica; la sua traslazione è in pixel e segue la scala.
        var t = source.transform
        let k = CGFloat(width) / CGFloat(max(source.width, 1))
        t.tx *= k
        t.ty *= k
        input.transform = t
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 90_000
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
    }

    func start(at time: CMTime) throws {
        guard writer.startWriting() else { throw writer.error ?? RenderError.commandFailed("scrittura video") }
        writer.startSession(atSourceTime: time)
    }

    func append(_ buffer: CVPixelBuffer, at time: CMTime) async throws {
        if let last, time <= last { return }          // due fotogrammi allo stesso istante fermerebbero la scrittura
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? RenderError.commandFailed("scrittura video") }
            try await Task.sleep(for: .milliseconds(3))
        }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? RenderError.commandFailed("scrittura video")
        }
        last = time
    }

    func finish(at end: CMTime) async throws {
        input.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RenderError.commandFailed("scrittura video") }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Copie leggere dei video pesanti.
public struct ProxyMaker: Sendable {
    public init() {}

    /// Vero per i video più grandi del Full HD.
    public func isUseful(for url: URL) async -> Bool {
        guard let source = try? await VideoRewriter.open(url) else { return false }
        return max(source.width, source.height) > 1920
    }

    public func make(from url: URL, to target: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await VideoRewriter.proxy(of: url, to: target, progress: progress)
    }
}
