import AVFoundation
import CoreGraphics
import EditorCore
import Foundation
import Vision

/// Trova dove sta il soggetto, fotogramma per fotogramma. Lavora su immagini piccole e già
/// raddrizzate: le coordinate valgono per qualunque orientamento di ripresa.
public struct SubjectAnalyzer: Sendable {
    public enum AnalysisError: Error, Sendable { case nothingFound, lost }

    public init() {}

    /// Volto più grande, altrimenti la zona che attira lo sguardo. Per l'inquadratura automatica.
    public func mainSubject(of clip: Clip, url: URL, rate: Double = 5,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [SubjectSample] {
        var samples: [SubjectSample] = [], last: Vec2?
        try await frames(of: clip, url: url, from: .zero, rate: rate, progress: progress) { time, image in
            if let center = Self.detect(image, near: last) {
                last = center
                samples.append(.init(time: time, center: center))
            }
            return true
        }
        guard !samples.isEmpty else { throw AnalysisError.nothingFound }
        return samples
    }

    /// Insegue ciò che si trova in `point` a partire da `start` (relativo alla clip).
    public func track(_ point: Vec2, in clip: Clip, url: URL, from start: MediaTime, rate: Double = 15,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [SubjectSample] {
        var samples: [SubjectSample] = []
        var observation: VNDetectedObjectObservation?
        let handler = VNSequenceRequestHandler()
        try await frames(of: clip, url: url, from: start, rate: rate, progress: progress) { time, image in
            if observation == nil {
                // Un volto sotto il punto dà un riquadro preciso; altrimenti un'area intorno.
                let box = Self.face(in: image, containing: point) ?? Self.visionRect(center: point, size: Vec2(0.18, 0.18))
                observation = VNDetectedObjectObservation(boundingBox: box)
                samples.append(.init(time: time, center: Self.center(box)))
                return true
            }
            guard let current = observation else { return false }
            let request = VNTrackObjectRequest(detectedObjectObservation: current)
            request.trackingLevel = .accurate
            try handler.perform([request], on: image)
            guard let next = request.results?.first as? VNDetectedObjectObservation, next.confidence > 0.3 else {
                return false            // perso di vista: si tiene il percorso fin qui
            }
            observation = next
            samples.append(.init(time: time, center: Self.center(next.boundingBox)))
            return true
        }
        guard samples.count > 2 else { throw AnalysisError.lost }
        return samples
    }

    // MARK: Rilevamento

    private static func detect(_ image: CGImage, near last: Vec2?) -> Vec2? {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let faces = VNDetectFaceRectanglesRequest(), saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        try? handler.perform([faces])
        if let results = faces.results, !results.isEmpty {
            // Grande e vicino a dov'era prima: con più persone l'inquadratura non salta dall'una all'altra.
            let best = results.max { a, b in score(a.boundingBox, last) < score(b.boundingBox, last) }
            return best.map { center($0.boundingBox) }
        }
        try? handler.perform([saliency])
        return saliency.results?.first?.salientObjects?.max { $0.confidence < $1.confidence }.map { center($0.boundingBox) }
    }

    private static func score(_ box: CGRect, _ last: Vec2?) -> Double {
        let area = Double(box.width * box.height)
        guard let last else { return area }
        let c = center(box)
        return area / (0.05 + hypot(c.x - last.x, c.y - last.y))
    }

    private static func face(in image: CGImage, containing p: Vec2) -> CGRect? {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return request.results?.map(\.boundingBox).first {
            $0.insetBy(dx: -$0.width * 0.4, dy: -$0.height * 0.4).contains(CGPoint(x: p.x, y: 1 - p.y))
        }
    }

    /// Vision mette l'origine in basso a sinistra; il resto dell'app in alto a sinistra.
    private static func center(_ r: CGRect) -> Vec2 { Vec2(Double(r.midX), 1 - Double(r.midY)) }

    private static func visionRect(center c: Vec2, size: Vec2) -> CGRect {
        let x = min(max(c.x - size.x / 2, 0), 1 - size.x), y = min(max(1 - c.y - size.y / 2, 0), 1 - size.y)
        return CGRect(x: x, y: y, width: size.x, height: size.y)
    }

    // MARK: Fotogrammi

    private func frames(of clip: Clip, url: URL, from start: MediaTime, rate: Double,
                        progress: @Sendable (Double) -> Void, _ body: (MediaTime, CGImage) throws -> Bool) async throws {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let tolerance = CMTime(seconds: 0.4 / rate, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let length = (clip.duration - start).seconds, count = max(1, Int(length * rate))
        for i in 0...count {
            try Task.checkCancellation()
            // L'ultimo istante cadrebbe oltre l'ultimo fotogramma.
            let local = min(start + MediaTime(seconds: Double(i) / rate), clip.duration - .init(seconds: 0.02))
            guard local >= start, let source = clip.sourceTime(atLocal: local),
                  let image = try? await generator.image(at: source.cmTime).image else { continue }
            if try !body(local, image) { break }
            progress(Double(i) / Double(count))
        }
        withExtendedLifetime(asset) {}
    }
}

extension CompositionBuilder {
    /// Proporzioni di un video come lo si vede, con la rotazione di ripresa applicata.
    public static func displayAspect(of url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw BuildError.missingTrack("video") }
        let (size, t) = try await track.load(.naturalSize, .preferredTransform)
        withExtendedLifetime(asset) {}
        let isTurned = abs(t.b) > abs(t.a)
        let width = Double(isTurned ? size.height : size.width), height = Double(isTurned ? size.width : size.height)
        return width / max(height, 1)
    }
}
