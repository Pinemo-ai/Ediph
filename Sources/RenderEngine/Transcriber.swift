import AVFoundation
import EditorCore
import Foundation
import Speech

public enum TranscriptionError: Error, Sendable {
    case unavailable, unsupportedLanguage, noAudio
}

/// Sottotitoli: trascrive l'audio del montaggio sul dispositivo, con il tempo di ogni parola.
public struct Transcriber: Sendable {
    let mediaRoot: URL
    public init(mediaRoot: URL) { self.mediaRoot = mediaRoot }

    /// Lingue disponibili su questo iPhone, comprese quelle da scaricare.
    public static func languages() async -> [Locale] {
        guard SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales
    }

    /// I tempi restituiti sono già quelli della timeline: si trascrive il montaggio, non i singoli file.
    public func words(in project: Project, locale: Locale) async throws -> [TextContent.Word] {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TranscriptionError.unsupportedLanguage
        }
        let audio = try await mixdown(project)
        defer { try? FileManager.default.removeItem(at: audio) }

        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()      // solo la prima volta per ogni lingua
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task { () -> [TextContent.Word] in
            var words: [TextContent.Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters)
                    words.append(.init(text: text, span: .init(start: MediaTime(range.start), duration: MediaTime(range.duration))))
                }
            }
            return words
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: audio)) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    /// Solo l'audio delle tracce video: la musica peggiorerebbe il riconoscimento.
    private func mixdown(_ project: Project) async throws -> URL {
        var speech = project
        for t in speech.tracks.indices where speech.tracks[t].kind == .audio {
            speech.tracks[t].clips.removeAll { $0.linkID == nil }
        }
        let timeline = try await CompositionBuilder(mediaRoot: mediaRoot).build(speech)
        guard !timeline.audioTracks.isEmpty else { throw TranscriptionError.noAudio }
        guard let session = AVAssetExportSession(asset: timeline.composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw RenderError.commandFailed("export audio")
        }
        session.audioMix = timeline.audioMix(for: speech)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try await session.export(to: url, as: .m4a)
        return url
    }
}
