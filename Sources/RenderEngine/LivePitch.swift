import AVFoundation
import EditorCore
import Foundation
import Observation

/// Intonatore dal vivo: ascolta il microfono e dice quale nota si sta cantando.
@MainActor
@Observable
public final class LivePitch {
    public private(set) var isListening = false
    /// Altezza in semitoni MIDI; nil quando non si canta.
    public private(set) var pitch: Double?
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var tap: Tap?

    public init() {}

    public func start() async throws {
        guard !isListening else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceRecorder.RecorderError.denied }
        // `.measurement`: niente riduzione del rumore né controllo del volume, che falserebbero la misura.
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try AVAudioSession.sharedInstance().setActive(true)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw VoiceRecorder.RecorderError.failed }
        let tap = Tap(rate: format.sampleRate) { [weak self] value in
            Task { @MainActor in if self?.isListening == true { self?.pitch = value } }
        }
        tap.install(on: engine.inputNode, format: format)
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw error
        }
        self.tap = tap
        isListening = true
    }

    public func stop() {
        guard isListening else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        tap = nil
        isListening = false
        pitch = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    /// Vive sul thread audio: nessun legame con il thread principale.
    private final class Tap: @unchecked Sendable {
        private let factor: Int
        private let detector: PitchDetector
        private let report: @Sendable (Double?) -> Void
        private var samples: [Float] = []

        init(rate: Double, report: @escaping @Sendable (Double?) -> Void) {
            // Circa 12 kHz bastano per la voce e costano un sedicesimo del calcolo a 48.
            factor = max(1, Int(rate / 12_000))
            detector = PitchDetector(rate: rate / Double(factor))
            self.report = report
        }

        nonisolated func install(on node: AVAudioInputNode, format: AVAudioFormat) {
            node.installTap(onBus: 0, bufferSize: 2048, format: format) { [self] buffer, _ in receive(buffer) }
        }

        private func receive(_ buffer: AVAudioPCMBuffer) {
            guard let data = buffer.floatChannelData?[0] else { return }
            for i in stride(from: 0, to: Int(buffer.frameLength) - factor + 1, by: factor) {
                var sum: Float = 0
                for k in 0..<factor { sum += data[i + k] }
                samples.append(sum / Float(factor))
            }
            if samples.count > detector.window { samples.removeFirst(samples.count - detector.window) }
            guard samples.count == detector.window else { return }
            report(samples.withUnsafeBufferPointer { detector.frequency(in: $0) }.map(PitchDetector.midi))
        }
    }
}
