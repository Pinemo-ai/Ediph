import AVFoundation
import Foundation
import Observation

/// Voce fuori campo: registra in un file mentre l'anteprima scorre.
@MainActor
@Observable
public final class VoiceRecorder {
    public enum RecorderError: Error, Sendable { case denied, failed }

    public private(set) var isRecording = false
    @ObservationIgnored private var recorder: AVAudioRecorder?

    public init() {}

    public func start(to url: URL) async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw RecorderError.denied }
        let session = AVAudioSession.sharedInstance()
        // `defaultToSpeaker`: senza, l'anteprima uscirebbe dalla capsula auricolare.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 128_000,
        ])
        guard recorder.record() else { throw RecorderError.failed }
        self.recorder = recorder
        isRecording = true
    }

    public func stop() {
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }
}
