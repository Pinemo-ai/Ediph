import AudioToolbox
import AVFoundation
import EditorCore
import Foundation

/// Riduzione del rumore, effetti vocali, equalizzatore e base karaoke. Elabora tutto il file, più veloce del tempo reale,
/// e ne scrive uno nuovo: durante il montaggio non costa nulla e i trim restano liberi.
public struct VoiceProcessor: Sendable {
    public enum ProcessingError: Error, Sendable { case unsupported, noAudio }

    public init() {}

    /// `source` può essere un video. `target` deve terminare in `.m4a`.
    public func process(_ source: URL, recipe: SoundRecipe, to target: URL) async throws {
        let audio = try await extractAudio(source)
        defer { try? FileManager.default.removeItem(at: audio) }
        do {
            // Il rendering occupa un thread per secondi: non va sul pool condiviso del thread principale.
            try await Task.detached(priority: .userInitiated) {
                var input = audio
                var temporary: [URL] = []
                defer { temporary.forEach { try? FileManager.default.removeItem(at: $0) } }
                func file() -> URL {
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
                    temporary.append(url)
                    return url
                }
                if let level = recipe.voiceLevel {
                    let voice = file(), result = file()
                    try Self.render(audio, units: Self.units(.clean, polish: false), to: voice)
                    try Self.subtract(voice, from: audio, keeping: Float(level), to: result)
                    input = result
                }
                try Self.render(input, units: Self.units(recipe), to: target)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    /// Base karaoke: il brano meno la voce isolata. Le due forme d'onda devono coincidere al
    /// campione, quindi il ritardo residuo si misura invece di fidarsi di quello dichiarato.
    private static func subtract(_ voiceURL: URL, from songURL: URL, keeping level: Float, to target: URL) throws {
        let song = try AVAudioFile(forReading: songURL), voice = try AVAudioFile(forReading: voiceURL)
        let format = song.processingFormat, channels = Int(format.channelCount)
        guard voice.processingFormat.channelCount == format.channelCount else { throw ProcessingError.unsupported }
        let lag = try delay(of: voice, against: song)
        song.framePosition = 0
        voice.framePosition = AVAudioFramePosition(max(0, lag))
        let output = try AVAudioFile(forWriting: target, settings: format.settings)
        let size: AVAudioFrameCount = 16_384
        guard let a = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size),
              let b = AVAudioPCMBuffer(pcmFormat: voice.processingFormat, frameCapacity: size) else { throw ProcessingError.unsupported }
        if lag < 0 {
            // Voce in anticipo: i primi campioni del brano passano intatti.
            try song.read(into: a, frameCount: min(size, AVAudioFrameCount(-lag)))
            try output.write(from: a)
        }
        while song.framePosition < song.length {
            try Task.checkCancellation()
            try song.read(into: a, frameCount: size)
            guard a.frameLength > 0 else { break }
            var got = 0
            if voice.framePosition < voice.length {
                try voice.read(into: b, frameCount: a.frameLength)
                got = Int(min(a.frameLength, b.frameLength))
            }
            if let x = a.floatChannelData, let v = b.floatChannelData {
                for c in 0..<channels { for i in 0..<got { x[c][i] -= (1 - level) * v[c][i] } }
            }
            try output.write(from: a)
        }
    }

    /// Ritardo della voce rispetto al brano, in campioni, misurato dove la voce è più forte.
    private static func delay(of voice: AVAudioFile, against song: AVAudioFile) throws -> Int {
        let reach = 3000, window = 24_000, size = AVAudioFrameCount(window + reach * 2)
        guard voice.length > AVAudioFramePosition(size) else { return 0 }
        guard let v = AVAudioPCMBuffer(pcmFormat: voice.processingFormat, frameCapacity: size),
              let s = AVAudioPCMBuffer(pcmFormat: song.processingFormat, frameCapacity: size) else { return 0 }
        var best: (power: Float, position: AVAudioFramePosition) = (0, 0)
        for k in 0..<24 {
            let position = (voice.length - AVAudioFramePosition(size)) * AVAudioFramePosition(k) / 24
            voice.framePosition = position
            try voice.read(into: v, frameCount: size)
            guard let x = v.floatChannelData?[0] else { return 0 }
            var power: Float = 0
            for i in 0..<Int(v.frameLength) { power += x[i] * x[i] }
            if power > best.power { best = (power, position) }
        }
        guard best.power > 1 else { return 0 }              // brano senza voce
        voice.framePosition = best.position
        song.framePosition = best.position
        try voice.read(into: v, frameCount: size)
        try song.read(into: s, frameCount: size)
        guard let x = v.floatChannelData?[0], let y = s.floatChannelData?[0], v.frameLength == size, s.frameLength == size else { return 0 }
        var top = (score: -Float.infinity, lag: 0)
        for lag in -reach...reach {
            var sum: Float = 0
            for i in 0..<window { sum += x[reach + i + lag] * y[reach + i] }
            if sum > top.score { top = (sum, lag) }
        }
        return top.lag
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

    private static func systemEffect(_ type: OSType) -> AVAudioUnitEffect {
        AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: type,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    }

    private static func units(_ recipe: SoundRecipe) -> [AVAudioUnit] {
        var chain = recipe.effect.map { units($0) } ?? []
        if recipe.equalizer.contains(where: { abs($0) >= 0.05 }) {
            let eq = AVAudioUnitEQ(numberOfBands: SoundRecipe.bands.count)
            for (i, frequency) in SoundRecipe.bands.enumerated() {
                let type: AVAudioUnitEQFilterType = i == 0 ? .lowShelf : i == SoundRecipe.bands.count - 1 ? .highShelf : .parametric
                set(eq.bands[i], type, Float(frequency), gain: Float(recipe.equalizer[i]))
            }
            eq.globalGain = -Float(max(0, recipe.equalizer.max() ?? 0)) * 0.5
            // Alzare le bande può superare il massimo: il limitatore evita la distorsione.
            chain += [eq, systemEffect(kAudioUnitSubType_PeakLimiter)]
        }
        return chain
    }

    private static func units(_ effect: VoiceEffect, polish: Bool = true) -> [AVAudioUnit] {
        switch effect {
        case .clean:
            // Separa la voce da tutto il resto con il modello di sistema.
            let isolation = systemEffect(kAudioUnitSubType_AUSoundIsolation)
            guard polish else { return [isolation] }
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

    private static func render(_ source: URL, units chain: [AVAudioUnit], to target: URL) throws {
        let input = try AVAudioFile(forReading: source), format = input.processingFormat
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let chunk: AVAudioFrameCount = 4096
        engine.attach(player)
        var previous: AVAudioNode = player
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

        // I passaggi intermedi restano senza compressione.
        let output = try AVAudioFile(forWriting: target, settings: target.pathExtension == "caf" ? format.settings : [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: 128_000 * Int(format.channelCount),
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
