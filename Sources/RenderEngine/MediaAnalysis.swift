import AVFoundation
import CoreGraphics
import EditorCore
import Foundation
import ImageIO

/// Miniature della timeline. Le richieste vicine nel tempo riusano la stessa immagine.
public actor ThumbnailStore {
    private struct Key: Hashable {
        var url: URL
        var bucket: Int
    }
    private var images: [Key: CGImage] = [:]
    private var order: [Key] = []
    private var running: [Key: Task<CGImage?, Never>] = [:]
    private var generators: [URL: AVAssetImageGenerator] = [:]
    private let limit = 600

    public init() {}

    /// `step`: intervallo in secondi entro cui una miniatura vale per tutte.
    public func image(for url: URL, isVideo: Bool, at seconds: Double, step: Double) async -> CGImage? {
        let step = max(step, 0.1)
        let key = Key(url: url, bucket: isVideo ? Int(seconds / step) * 1000 + Int(step * 10) : 0)
        if let image = images[key] { return image }
        if let task = running[key] { return await task.value }
        let task: Task<CGImage?, Never>
        if isVideo {
            let generator = generators[url] ?? {
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 200, height: 200)
                // Il fotogramma chiave più vicino: molto più rapido di uno esatto.
                g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 1)
                g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 1)
                generators[url] = g
                return g
            }()
            let box = Unchecked(value: generator)
            let time = CMTime(seconds: Double(Int(seconds / step)) * step, preferredTimescale: 600)
            task = Task { try? await box.value.image(at: time).image }
        } else {
            task = Task {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                kCGImageSourceCreateThumbnailWithTransform: true,
                                                kCGImageSourceThumbnailMaxPixelSize: 200]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image {
            images[key] = image
            order.append(key)
            if order.count > limit { images[order.removeFirst()] = nil }
        }
        return image
    }
}

/// Lettura dell'audio: livelli per la forma d'onda, campioni per i battiti.
public actor AudioAnalyzer {
    private var levels: [URL: AudioLevels] = [:]
    private var running: [URL: Task<AudioLevels?, Never>] = [:]
    public static let rate = 11_025.0

    public init() {}

    public func levels(for url: URL) async -> AudioLevels? {
        if let done = levels[url] { return done }
        if let task = running[url] { return await task.value }
        let task = Task.detached(priority: .utility) { () -> AudioLevels? in
            let step = 0.02, block = Int(Self.rate * step)
            var peaks: [Float] = [], rms: [Float] = [], rest: [Float] = []
            do {
                try await Self.read(url) { chunk in
                    // A blocchi: un file di un'ora non finisce mai tutto in memoria.
                    rest += chunk
                    let whole = rest.count / block * block
                    let part = AudioLevels(samples: Array(rest[0..<whole]), rate: Self.rate, step: step)
                    peaks += part.peaks
                    rms += part.rms
                    rest.removeFirst(whole)
                    return true
                }
            } catch { return nil }
            return AudioLevels(step: Double(block) / Self.rate, peaks: peaks, rms: rms)
        }
        running[url] = task
        let result = await task.value
        running[url] = nil
        levels[url] = result
        return result
    }

    /// Campioni mono a `rate`, per i confronti tra registrazioni. `span` è nel tempo del file.
    public func samples(for url: URL, span: TimeSpan? = nil) async throws -> [Float] {
        try await Task.detached(priority: .userInitiated) {
            let first = Int((span?.start.seconds ?? 0) * Self.rate)
            let last = min(Int((span?.end.seconds ?? 600) * Self.rate), first + Int(Self.rate * 600))
            var position = 0, result: [Float] = []
            try await Self.read(url) { chunk in
                let from = max(0, first - position), to = min(chunk.count, last - position)
                if from < to { result += chunk[from..<to] }
                position += chunk.count
                return position < last
            }
            return result
        }.value
    }

    /// Altezza della voce ogni due centesimi di secondo, nel tempo del file a partire da `span.start`.
    public func pitch(for url: URL, span: TimeSpan) async throws -> [Float] {
        let samples = try await samples(for: url, span: span)
        return await Task.detached(priority: .userInitiated) { PitchDetector(rate: Self.rate).track(samples) }.value
    }

    /// Battiti dei primi dieci minuti del brano.
    public func beats(for url: URL) async throws -> [MediaTime] {
        try await Task.detached(priority: .userInitiated) {
            var samples: [Float] = []
            try await Self.read(url) { chunk in
                samples += chunk
                return samples.count < Int(Self.rate * 600)
            }
            return BeatDetector.beats(samples: samples, rate: Self.rate)
        }.value
    }

    private static func read(_ url: URL, _ body: ([Float]) -> Bool) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1, AVSampleRateKey: rate,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RenderError.commandFailed("lettura audio") }
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let data = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(data)
            var chunk = [Float](repeating: 0, count: bytes / 4)
            _ = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes / 4 * 4, destination: $0.baseAddress!)
            }
            if !body(chunk) { reader.cancelReading(); return }
        }
        if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura audio") }
        withExtendedLifetime(asset) {}
    }
}
