import AVFoundation
import EditorCore
import Foundation

/// Testo letto ad alta voce, sul dispositivo e senza limiti di caratteri.
public struct SpeechMaker: Sendable {
    public enum SpeechError: Error, Sendable { case empty }

    public struct Voice: Identifiable, Hashable, Sendable {
        public var id: String
        public var name: String
        public var isHighQuality: Bool
    }

    public init() {}

    /// Voci installate per una lingua, le migliori per prime.
    public static func voices(language: String) -> [Voice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
            .sorted { ($0.quality.rawValue, $1.name) > ($1.quality.rawValue, $0.name) }
            .map { .init(id: $0.identifier, name: $0.name, isHighQuality: $0.quality != .default) }
    }

    /// `rate` e `pitch`: 1 = normali.
    public func speak(_ text: String, voice: Voice.ID?, rate: Double = 1, pitch: Double = 1, to target: URL) async throws {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice.flatMap(AVSpeechSynthesisVoice.init(identifier:))
        utterance.rate = min(max(AVSpeechUtteranceDefaultSpeechRate * Float(rate), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = Float(min(max(pitch, 0.5), 2))
        let synthesizer = AVSpeechSynthesizer(), writer = Writer(target)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            writer.done = done
            synthesizer.write(utterance) { writer.receive($0) }
        }
        withExtendedLifetime(synthesizer) {}
    }

    /// I blocchi arrivano in sequenza; uno vuoto segna la fine.
    private final class Writer: @unchecked Sendable {
        private let target: URL
        private var file: AVAudioFile?
        private let lock = NSLock()
        var done: CheckedContinuation<Void, any Error>?

        init(_ target: URL) { self.target = target }

        func receive(_ buffer: AVAudioBuffer) {
            lock.withLock {
                guard let done, let pcm = buffer as? AVAudioPCMBuffer else { return }
                guard pcm.frameLength > 0 else {
                    self.done = nil
                    let isEmpty = file == nil
                    file = nil                      // chiude il file
                    if isEmpty { done.resume(throwing: SpeechError.empty) } else { done.resume() }
                    return
                }
                do {
                    if file == nil {
                        file = try AVAudioFile(forWriting: target, settings: pcm.format.settings,
                                               commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try file?.write(from: pcm)
                } catch {
                    self.done = nil
                    done.resume(throwing: error)
                }
            }
        }
    }
}
