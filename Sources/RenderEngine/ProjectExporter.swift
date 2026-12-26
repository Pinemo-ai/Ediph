import AVFoundation
import EditorCore
import Foundation
import Photos

public struct ExportSettings: Hashable, Sendable {
    public enum Resolution: Int, CaseIterable, Sendable { case hd720 = 720, hd1080 = 1080, uhd4K = 2160 }
    public enum Codec: String, CaseIterable, Sendable { case hevc, h264, proRes }
    public enum AudioCodec: String, CaseIterable, Sendable { case aac, lossless, pcm }

    public var resolution = Resolution.hd1080
    public var frameRate = FrameRate.fps30
    public var codec = Codec.hevc
    /// Megabit al secondo; nil lascia decidere al sistema.
    public var videoMbps: Double?
    public var audioCodec = AudioCodec.aac
    public var audioKbps = 256
    public var sampleRate = 48_000
    /// Solo la colonna sonora: m4a, oppure wav se non compressa.
    public var audioOnly = false
    public init() {}

    /// Il percorso automatico del sistema basta finché nessuno chiede valori precisi.
    var isAutomatic: Bool {
        !audioOnly && codec != .proRes && videoMbps == nil && audioCodec == .aac && audioKbps == 256 && sampleRate == 48_000
    }

    public var fileExtension: String {
        if audioOnly { return audioCodec == .pcm ? "wav" : "m4a" }
        return codec == .h264 && audioCodec == .aac ? "mp4" : "mov"
    }

    /// Stima indicativa della dimensione, per avvisare prima di partire.
    public func estimatedBytes(duration: Double, aspect: Double) -> Int {
        let audio = switch audioCodec {
        case .aac: Double(audioKbps) * 125
        case .lossless: Double(sampleRate) * 6 * 0.6
        case .pcm: Double(sampleRate) * 6
        }
        if audioOnly { return Int(audio * duration) }
        if let videoMbps, codec != .proRes { return Int((videoMbps * 125_000 + audio) * duration) }
        let short = Double(resolution.rawValue), pixels = short * short * max(aspect, 1 / aspect)
        let bitsPerPixel = switch codec { case .hevc: 0.09; case .h264: 0.14; case .proRes: 2.4 }
        return Int(pixels * frameRate.framesPerSecond * bitsPerPixel * duration / 8 + duration * audio)
    }
}

/// Esporta con lo stesso compositor dell'anteprima: ciò che si vede è ciò che si ottiene.
public struct ProjectExporter: Sendable {
    let mediaRoot: URL
    public init(mediaRoot: URL) { self.mediaRoot = mediaRoot }

    public func export(_ project: Project, settings: ExportSettings = .init(), to url: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let timeline = try await CompositionBuilder(mediaRoot: mediaRoot).build(project)
        guard settings.isAutomatic else {
            try? FileManager.default.removeItem(at: url)
            try await CustomExport(settings: settings).run(timeline, project, to: url, progress: progress)
            LayerResources.shared.purge()
            return
        }
        let preset = settings.codec == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: timeline.composition, presetName: preset) else {
            throw RenderError.commandFailed("export session")
        }
        session.videoComposition = timeline.videoComposition(
            for: project, shortSide: Double(settings.resolution.rawValue), frameRate: settings.frameRate)
        session.audioMix = timeline.audioMix(for: project)
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: url)

        let box = Unchecked(value: session)
        let monitor = Task {
            for await state in box.value.states(updateInterval: 0.2) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { monitor.cancel() }
        try await withTaskCancellationHandler {
            try await box.value.export(to: url, as: settings.codec == .hevc ? .mov : .mp4)
        } onCancel: {
            box.value.cancelExport()
        }
        LayerResources.shared.purge()
    }
}

public enum PhotoLibrary {
    public enum SaveError: Error, Sendable { case denied }

    /// Chiede solo il permesso di aggiungere: l'app non legge la libreria dell'utente.
    public static func save(video url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
