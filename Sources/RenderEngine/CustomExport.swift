import AVFoundation
import CoreVideo
import EditorCore
import Foundation

/// Export con codifica e bitrate scelti dall'utente. Usa lo stesso compositor dell'anteprima.
struct CustomExport {
    let settings: ExportSettings

    func run(_ timeline: BuiltTimeline, _ project: Project, to url: URL, progress: @Sendable (Double) -> Void) async throws {
        let composition = timeline.composition
        let reader = try AVAssetReader(asset: composition)
        let type: AVFileType = switch settings.fileExtension {
        case "wav": .wav
        case "m4a": .m4a
        case "mp4": .mp4
        default: .mov
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.shouldOptimizeForNetworkUse = true
        var lanes: [(output: AVAssetReaderOutput, input: AVAssetWriterInput)] = []

        if !settings.audioOnly {
            let video = timeline.videoComposition(for: project, shortSide: Double(settings.resolution.rawValue), frameRate: settings.frameRate)
            let output = AVAssetReaderVideoCompositionOutput(
                videoTracks: composition.tracks.filter { $0.mediaType == .video },
                videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)])
            output.videoComposition = video
            output.alwaysCopiesSampleData = false
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(video.renderSize))
            lanes.append((output, input))
        }
        let audioTracks = composition.tracks.filter { $0.mediaType == .audio }
        if !audioTracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVNumberOfChannelsKey: 2, AVSampleRateKey: Double(settings.sampleRate),
            ])
            output.audioMix = timeline.audioMix(for: project)
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            lanes.append((output, AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)))
        }
        guard !lanes.isEmpty else { throw RenderError.commandFailed("il montaggio non contiene audio") }
        for lane in lanes {
            lane.input.expectsMediaDataInRealTime = false
            guard reader.canAdd(lane.output), writer.canAdd(lane.input) else { throw RenderError.commandFailed("formato non disponibile su questo iPhone") }
            reader.add(lane.output)
            writer.add(lane.input)
        }
        guard writer.startWriting() else { throw writer.error ?? RenderError.commandFailed("scrittura") }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? RenderError.commandFailed("lettura")
        }
        writer.startSession(atSourceTime: .zero)

        let duration = max(project.duration.seconds, 0.1)
        var open = Set(lanes.indices)
        do {
            while !open.isEmpty {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw writer.error ?? RenderError.commandFailed("scrittura") }
                var moved = false
                // Un campione per traccia a turno: audio e video restano vicini nel file.
                for i in open.sorted() where lanes[i].input.isReadyForMoreMediaData {
                    moved = true
                    guard let sample = autoreleasepool(invoking: { lanes[i].output.copyNextSampleBuffer() }) else {
                        lanes[i].input.markAsFinished()
                        open.remove(i)
                        continue
                    }
                    guard lanes[i].input.append(sample) else { throw writer.error ?? RenderError.commandFailed("scrittura") }
                    if i == 0 { progress(min(1, CMSampleBufferGetPresentationTimeStamp(sample).seconds / duration)) }
                }
                if !moved { try await Task.sleep(for: .milliseconds(3)) }
            }
            if reader.status == .failed { throw reader.error ?? RenderError.commandFailed("lettura") }
            await writer.finishWriting()
            if writer.status != .completed { throw writer.error ?? RenderError.commandFailed("scrittura") }
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func videoSettings(_ size: CGSize) -> [String: Any] {
        var result: [String: Any] = [
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        switch settings.codec {
        case .proRes:
            result[AVVideoCodecKey] = AVVideoCodecType.proRes422
            return result           // ProRes ha una qualità fissa: nessun bitrate da impostare
        case .hevc: result[AVVideoCodecKey] = AVVideoCodecType.hevc
        case .h264: result[AVVideoCodecKey] = AVVideoCodecType.h264
        }
        let automatic = Double(size.width * size.height) * settings.frameRate.framesPerSecond * (settings.codec == .hevc ? 0.09 : 0.14)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(settings.videoMbps.map { $0 * 1_000_000 } ?? automatic),
            AVVideoExpectedSourceFrameRateKey: Int(settings.frameRate.framesPerSecond.rounded()),
        ]
        if settings.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        result[AVVideoCompressionPropertiesKey] = compression
        return result
    }

    private var audioSettings: [String: Any] {
        var result: [String: Any] = [AVNumberOfChannelsKey: 2, AVSampleRateKey: Double(settings.sampleRate)]
        switch settings.audioCodec {
        case .aac:
            result[AVFormatIDKey] = kAudioFormatMPEG4AAC
            result[AVEncoderBitRateKey] = settings.audioKbps * 1000
        case .lossless:
            result[AVFormatIDKey] = kAudioFormatAppleLossless
            result[AVEncoderBitDepthHintKey] = 24
        case .pcm:
            result[AVFormatIDKey] = kAudioFormatLinearPCM
            result[AVLinearPCMBitDepthKey] = 24
            result[AVLinearPCMIsFloatKey] = false
            result[AVLinearPCMIsBigEndianKey] = false
            result[AVLinearPCMIsNonInterleaved] = false
        }
        return result
    }
}
