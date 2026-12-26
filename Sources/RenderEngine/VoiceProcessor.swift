import AudioToolbox
import AVFoundation
import EditorCore
import Foundation

/// Riduzione del rumore ed effetti vocali. Elabora tutto il file, più veloce del tempo reale,
/// e ne scrive uno nuovo: durante il montaggio non costa nulla e i trim restano liberi.
public struct VoiceProcessor: Sendable {
    public enum ProcessingError: Error, Sendable { case unsupported, noAudio }

    public init() {}

    /// `source` può essere un video. `target` deve terminare in `.m4a`.
    public func process(_ source: URL, effect: VoiceEffect, to target: URL) async throws {
        let audio = try await extractAudio(source)
        defer { try? FileManager.default.removeItem(at: audio) }
        do {
            // Il rendering occupa un thread per secondi: non va sul pool condiviso del thread principale.
            try await Task.detached(priority: .userInitiated) { try Self.render(audio, effect: effect, to: target) }.value
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    private func extractAudio(_ source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw ProcessingError.noAudio }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ProcessingError.unsupported
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        try await session.export(to: url, as: .m4a)
        return url
    }

    private static func units(_ effect: VoiceEffect) -> [AVAudioUnit] {
        switch effect {
        case .clean:
            // Separa la voce da tutto il resto con il modello di sistema.
            let isolation = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
                componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
            let eq = AVAudioUnitEQ(numberOfBands: 2)
            set(eq.bands[0], .highPass, 80)             // rimbombo e vento
            set(eq.bands[1], .parametric, 3200, gain: 2.5)     // presenza
            return [isolation, eq]
        case .telephone:
            let eq = AVAudioUnitEQ(numberOfBands: 3)
            set(eq.bands[0], .highPass, 420)
            set(eq.bands[1], .lowPass, 3000)
            set(eq.bands[2], .parametric, 1600, gain: 8)
            let distortion = AVAudioUnitDistortion()
            distortion.loadFactoryPreset(.speechRadioTower)
            distortion.wetDryMix = 12
            return [eq, distortion]
        case .hall:
            let reverb = AVAudioUnitReverb()
            reverb.loadFactoryPreset(.largeHall)
            reverb.wetDryMix = 35
            return [reverb]
        case .high, .deep:
            let pitch = AVAudioUnitTimePitch()
            pitch.pitch = effect == .high ? 700 : -500          // centesimi di semitono
            return [pitch]
        case .robot:
            let delay = AVAudioUnitDelay()
            delay.delayTime = 0.012                             // ritardo brevissimo: timbro metallico
            delay.feedback = 65
            delay.wetDryMix = 50
            delay.lowPassCutoff = 9000
            return [delay]
        }
    }

    private static func set(_ band: AVAudioUnitEQFilterParameters, _ type: AVAudioUnitEQFilterType, _ frequency: Float, gain: Float = 0) {
        band.filterType = type
        band.frequency = frequency
        band.gain = gain
        band.bandwidth = 1
        band.bypass = false
    }

    private static func render(_ source: URL, effect: VoiceEffect, to target: URL) throws {
        let input = try AVAudioFile(forReading: source), format = input.processingFormat
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let chunk: AVAudioFrameCount = 4096
        engine.attach(player)
        var previous: AVAudioNode = player
        let chain = units(effect)
        for unit in chain {
            engine.attach(unit)
            engine.connect(previous, to: unit, format: format)
            previous = unit
        }
        engine.connect(previous, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunk)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(input, at: nil, completionHandler: nil)
        player.play()

        let output = try AVAudioFile(forWriting: target, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 96_000 * Int(format.channelCount),
        ])
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else {
            throw ProcessingError.unsupported
        }
        // Le unità ritardano il suono: si scarta l'inizio, così la voce resta in sincrono con il labiale.
        let latency = chain.reduce(0.0) { $0 + $1.auAudioUnit.latency }
        var skip = AVAudioFramePosition(latency * format.sampleRate)
        var left = input.length, stalls = 0
        while left > 0 {
            try Task.checkCancellation()
            let wanted = AVAudioFrameCount(min(Int64(chunk), skip > 0 ? min(skip, Int64(chunk)) : left))
            switch try engine.renderOffline(wanted, to: buffer) {
            case .success:
                if skip > 0 { skip -= AVAudioFramePosition(buffer.frameLength); continue }
                try output.write(from: buffer)
                left -= AVAudioFramePosition(buffer.frameLength)
                stalls = 0
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                stalls += 1             // di solito passa subito; se non passa, meglio un errore che un blocco
                if stalls > 1000 { throw ProcessingError.unsupported }
            case .error:
                throw ProcessingError.unsupported
            @unknown default:
                throw ProcessingError.unsupported
            }
        }
    }
}
