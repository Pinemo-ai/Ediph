import AVFoundation
import CoreVideo
import Foundation

/// Un secondo di video nero, creato una volta sola e tenuto nella cache dell'app.
actor BlankVideo {
    static let shared = BlankVideo()
    private var ready: AVURLAsset?

    func asset() async throws -> AVURLAsset {
        if let ready { return ready }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let url = folder.appendingPathComponent("blank-v1.mp4")
        if !FileManager.default.fileExists(atPath: url.path) {
            // Si scrive altrove e si sposta alla fine: un'interruzione non lascia un file rotto.
            let partial = folder.appendingPathComponent(UUID().uuidString + ".mp4")
            try await write(to: partial)
            try FileManager.default.moveItem(at: partial, to: url)
        }
        let asset = AVURLAsset(url: url)
        ready = asset
        return asset
    }

    private func write(to url: URL) async throws {
        let side = 128
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RenderError.commandFailed("writer") }
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw RenderError.textureCreation(status) }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * side)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)) else {
                throw writer.error ?? RenderError.commandFailed("writer")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? RenderError.commandFailed("writer") }
    }
}
