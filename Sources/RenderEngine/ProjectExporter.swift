import AVFoundation
import EditorCore
import Foundation
import Photos

public struct ExportSettings: Hashable, Sendable {
    public enum Resolution: Int, CaseIterable, Sendable { case hd720 = 720, hd1080 = 1080, uhd4K = 2160 }
    public enum Codec: String, CaseIterable, Sendable { case hevc, h264 }

    public var resolution = Resolution.hd1080
    public var frameRate = FrameRate.fps30
    public var codec = Codec.hevc
    public init() {}

    /// Stima indicativa della dimensione, per avvisare prima di partire.
    public func estimatedBytes(duration: Double, aspect: Double) -> Int {
        let short = Double(resolution.rawValue), pixels = short * short * max(aspect, 1 / aspect)
        let bitsPerPixel = codec == .hevc ? 0.09 : 0.14
        return Int(pixels * frameRate.framesPerSecond * bitsPerPixel * duration / 8 + duration * 32_000)
    }
}

/// Esporta con lo stesso compositor dell'anteprima: ciò che si vede è ciò che si ottiene.
public struct ProjectExporter: Sendable {
    let mediaRoot: URL
    public init(mediaRoot: URL) { self.mediaRoot = mediaRoot }

    public func export(_ project: Project, settings: ExportSettings = .init(), to url: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let timeline = try await CompositionBuilder(mediaRoot: mediaRoot).build(project)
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
