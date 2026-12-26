import AVFoundation
import CoreGraphics
import CoreVideo
import EditorCore
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Misura come si muove l'inquadratura, fotogramma per fotogramma. Il video non viene riscritto:
/// la correzione si applica mentre si disegna, quindi non si perde qualità e si può cambiare in ogni momento.
public struct Stabilizer: Sendable {
    public enum StabilizerError: Error, Sendable { case tooShort, noDetail }
    public init() {}

    public func analyze(_ url: URL, span: TimeSpan, progress: @escaping @Sendable (Double) -> Void) async throws -> Stabilization {
        let direction = try await calibrate(url, at: span.start)
        let source = try await VideoRewriter.open(url)
        let size = VideoRewriter.fit(source.width, source.height, limit: 480)
        let (reader, output) = try VideoRewriter.reader(source, span: span, settings: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        let t = source.transform
        let isTurned = abs(t.b) > abs(t.a)
        let upright = isTurned ? Vec2(Double(size.height), Double(size.width)) : Vec2(Double(size.width), Double(size.height))
        var previous: CVPixelBuffer?
        var motion: [Vec2] = [], times: [Double] = []
        while let sample = autoreleasepool(invoking: { output.copyNextSampleBuffer() }) {
            try Task.checkCancellation()
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if let previous {
                var move = Vec2.zero
                let request = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: buffer, options: [:])
                try? VNImageRequestHandler(cvPixelBuffer: previous, options: [:]).perform([request])
                if let shift = request.results?.first?.alignmentTransform {
                    let raw = Vec2(Double(shift.tx) * direction.x, Double(shift.ty) * direction.y)
                    // Oltre il 15% in un fotogramma non è mano che trema: è uno stacco o un errore.
                    if abs(raw.x) < Double(size.width) * 0.15, abs(raw.y) < Double(size.height) * 0.15 {
                        // Dal fotogramma registrato a quello raddrizzato.
                        let x: Double = Double(t.a) * raw.x + Double(t.c) * raw.y
                        let y: Double = Double(t.b) * raw.x + Double(t.d) * raw.y
                        move = Vec2(x / upright.x, y / upright.y)
                    }
                }
                motion.append(move)
            }
            previous = buffer
            times.append(time)
            progress(min(1, (time - span.start.seconds) / max(span.duration.seconds, 0.01)))
        }
        if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura video") }
        guard times.count > 10, let first = times.first, let last = times.last, last > first else { throw StabilizerError.tooShort }
        return Stabilization(start: first, step: (last - first) / Double(times.count - 1), motion: motion)
    }

    /// Il verso degli assi restituiti dal sistema si misura spostando un'immagine di una quantità nota:
    /// un segno sbagliato raddoppierebbe il mosso invece di toglierlo.
    private func calibrate(_ url: URL, at time: MediaTime) async throws -> Vec2 {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 480, height: 480)
        let image = try await generator.image(at: time.cmTime).image
        withExtendedLifetime(asset) {}
        let shift = 12, width = image.width - shift, height = image.height - shift
        // Ritagliando più a destra e più in basso, il contenuto si sposta a sinistra e in alto di 12 pixel.
        guard width > 40, height > 40, let a = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)),
              let b = image.cropping(to: CGRect(x: shift, y: shift, width: width, height: height)) else { throw StabilizerError.noDetail }
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: b, options: [:])
        try VNImageRequestHandler(cgImage: a, options: [:]).perform([request])
        guard let result = request.results?.first?.alignmentTransform, abs(result.tx) > 6, abs(result.ty) > 6 else { throw StabilizerError.noDetail }
        return Vec2(result.tx > 0 ? -1 : 1, result.ty > 0 ? -1 : 1)
    }
}

/// Estrae fotogrammi, già raddrizzati.
public enum StillFrame {
    /// Colori di una clip, da cinque fotogrammi distribuiti; o di una foto.
    public static func statistics(of url: URL, span: TimeSpan?) async throws -> ColorStatistics? {
        var points: [[Double]] = []
        if let span {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = CGSize(width: 96, height: 96)
            for k in 0..<5 {
                let time = span.start + span.duration.scaled(by: (Double(k) + 0.5) / 5)
                if let image = try? await generator.image(at: time.cmTime).image { points += pixels(image) }
            }
            withExtendedLifetime(asset) {}
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                  ] as CFDictionary) {
            points = pixels(image)
        }
        return ColorStatistics(rgb: points)
    }

    private static func pixels(_ image: CGImage) -> [[Double]] {
        let width = min(image.width, 160), height = min(image.height, 160)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return [] }
        var points: [[Double]] = []
        points.reserveCapacity(width * height)
        for i in stride(from: 0, to: data.count, by: 4) {
            let r = Double(data[i]) / 255, g = Double(data[i + 1]) / 255, b = Double(data[i + 2]) / 255
            points.append([r, g, b])
        }
        return points
    }

    public static func save(from url: URL, at time: MediaTime, to target: URL) async throws {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: time.cmTime).image
        withExtendedLifetime(asset) {}
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RenderError.commandFailed("fermo immagine")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.commandFailed("fermo immagine") }
    }
}
