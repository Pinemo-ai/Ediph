import AVFoundation
import EditorCore
import Foundation

/// Esporta con lo stesso compositor dell'anteprima: ciò che si vede è ciò che si ottiene.
public struct ProjectExporter: Sendable {
    let mediaRoot: URL
    let preset: String

    public init(mediaRoot: URL, preset: String = AVAssetExportPresetHEVCHighestQuality) {
        self.mediaRoot = mediaRoot
        self.preset = preset
    }

    public func export(_ project: Project, to url: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let timeline = try await CompositionBuilder(mediaRoot: mediaRoot).build(project)
        guard let session = AVAssetExportSession(asset: timeline.composition,
                                                 presetName: preset) else {
            throw RenderError.commandFailed("export session")
        }
        session.videoComposition = timeline.videoComposition(for: project)
        session.audioMix = timeline.audioMix(for: project)
        try? FileManager.default.removeItem(at: url)

        let box = Unchecked(value: session)
        let monitor = Task {
            for await state in box.value.states(updateInterval: 0.2) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { monitor.cancel() }
        try await session.export(to: url, as: .mov)
    }
}
