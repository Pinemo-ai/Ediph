import Foundation

/// Livelli dell'audio a passo costante, da 0 a 1. Bastano per disegnare la forma d'onda
/// e per riconoscere la voce, senza tenere in memoria i campioni.
public struct AudioLevels: Hashable, Codable, Sendable {
    public var step: Double         // secondi
    public var peaks: [Float]
    public var rms: [Float]

    public init(step: Double, peaks: [Float], rms: [Float]) {
        self.step = step
        self.peaks = peaks
        self.rms = rms
    }

    public init(samples: [Float], rate: Double, step: Double = 0.02) {
        let n = max(1, Int(rate * step))
        var p: [Float] = [], r: [Float] = []
        for start in stride(from: 0, to: samples.count, by: n) {
            var peak: Float = 0, sum: Float = 0
            let end = min(start + n, samples.count)
            for i in start..<end { peak = max(peak, abs(samples[i])); sum += samples[i] * samples[i] }
            p.append(peak)
            r.append((sum / Float(end - start)).squareRoot())
        }
        self.init(step: step, peaks: p, rms: r)
    }

    /// Picco massimo tra due istanti del file.
    public func peak(from a: Double, to b: Double) -> Float {
        let i = max(0, Int(a / step)), j = min(peaks.count, max(i + 1, Int((b / step).rounded(.up))))
        return i < j ? peaks[i..<j].max() ?? 0 : 0
    }
}

public enum VoiceActivity {
    /// Tratti in cui si parla. La soglia si adatta al rumore di fondo della registrazione.
    public static func spans(_ levels: AudioLevels, joinGap: Double = 0.4, minimum: Double = 0.12) -> [TimeSpan] {
        guard !levels.rms.isEmpty else { return [] }
        let sorted = levels.rms.sorted()
        let floor = sorted[sorted.count / 10], loud = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        guard loud > 0.005 else { return [] }                      // silenzio
        let threshold = max(floor * 2, loud * 0.15)
        // Livello quasi costante sopra la soglia di udibilità: è tutto attivo.
        var raw: [(Double, Double)] = []
        for (i, v) in levels.rms.enumerated() where v > (floor > loud * 0.5 ? loud * 0.15 : threshold) {
            let t = Double(i) * levels.step
            if let last = raw.last, t - last.1 <= joinGap { raw[raw.count - 1].1 = t + levels.step }
            else { raw.append((t, t + levels.step)) }
        }
        return raw.filter { $0.1 - $0.0 >= minimum }.map {
            .init(from: .init(seconds: $0.0), to: .init(seconds: $0.1))
        }
    }
}

extension Clip {
    /// Porta un tratto del file sorgente sulla timeline, tagliandolo ai bordi della clip.
    public func timelineSpan(ofSource source: TimeSpan) -> TimeSpan? {
        guard let range = media?.sourceRange, range.duration > .zero, source.overlaps(range) else { return nil }
        func local(_ t: MediaTime) -> MediaTime {
            let target = Double((t.clamped(range.start, range.end) - range.start).ticks) / Double(range.duration.ticks)
            if speed.isConstant { return duration.scaled(by: target) }
            // L'integrale della velocità è crescente: basta una bisezione.
            var low = 0.0, high = 1.0
            for _ in 0..<40 {
                let mid = (low + high) / 2
                if speed.integral(mid) / speed.average < target { low = mid } else { high = mid }
            }
            return duration.scaled(by: (low + high) / 2)
        }
        return .init(from: start + local(source.start), to: start + local(source.end))
    }
}

extension Project {
    /// Abbassa la musica quando qualcuno parla. `voice`: tratti di voce in tempo timeline.
    /// Scrive normali keyframe di volume, quindi il risultato si può ritoccare a mano.
    public mutating func duck(_ music: Clip.ID, under voice: [TimeSpan], level: Double = 0.25,
                              attack: Double = 0.2, release: Double = 0.5) throws {
        try update(music) { clip in
            let full = clip.volume.keyframes.map(\.value).max() ?? clip.volume.base
            let a = MediaTime(seconds: attack), r = MediaTime(seconds: release)
            // Pause più corte di attacco + rilascio non fanno risalire la musica.
            var spans: [TimeSpan] = []
            for s in voice.sorted(by: { $0.start < $1.start }) where s.overlaps(clip.span) {
                if let last = spans.last, s.start - last.end < a + r {
                    spans[spans.count - 1] = .init(from: last.start, to: max(last.end, s.end))
                } else { spans.append(s) }
            }
            var keys: [Keyframe<Double>] = []
            for s in spans {
                let start = s.start - clip.start, end = s.end - clip.start
                keys.append(.init(time: start - a, value: full, easing: .linear))
                keys.append(.init(time: start, value: full * level, easing: .linear))
                keys.append(.init(time: end, value: full * level, easing: .linear))
                keys.append(.init(time: end + r, value: full, easing: .linear))
            }
            clip.volume = Animatable(full, keyframes: keys)
        }
    }
}

public enum BeatDetector {
    /// Battiti di un brano: energia che cresce di colpo rispetto al suo andamento locale,
    /// poi allineata alla griglia del tempo dominante (60-180 bpm).
    public static func beats(samples: [Float], rate: Double) -> [MediaTime] {
        let hop = max(1, Int(rate * 0.01)), step = Double(hop) / rate
        guard samples.count > hop * 200 else { return [] }
        // Due bande con un filtro a un polo: la cassa sta sotto i 150 Hz circa.
        let k = Float(1 - exp(-2 * Double.pi * 150 / rate))
        var low: Float = 0
        var energy: [Double] = []
        for start in stride(from: 0, to: samples.count - hop, by: hop) {
            var bass: Float = 0, rest: Float = 0
            for i in start..<(start + hop) {
                low += k * (samples[i] - low)
                bass += low * low
                rest += (samples[i] - low) * (samples[i] - low)
            }
            energy.append(log1p(1000 * Double(bass) / Double(hop)) + 0.5 * log1p(1000 * Double(rest) / Double(hop)))
        }
        var onset = [0.0]
        for i in 1..<energy.count { onset.append(max(0, energy[i] - energy[i - 1])) }
        let mean = onset.reduce(0, +) / Double(onset.count)
        guard mean > 1e-6 else { return [] }

        // Tempo: autocorrelazione dell'inviluppo, con preferenza per valori vicini a 120 bpm.
        var best = (score: 0.0, lag: 0)
        for lag in Int(60 / 180 / step)...Int(60 / 60 / step) {
            var sum = 0.0
            for i in lag..<onset.count { sum += (onset[i] - mean) * (onset[i - lag] - mean) }
            let octave = log2(60 / (Double(lag) * step) / 120)
            let score = sum / Double(onset.count - lag) * exp(-0.5 * octave * octave / 0.5)
            if score > best.score { best = (score, lag) }
        }
        guard best.lag > 0 else { return [] }

        // Programmazione dinamica: la sequenza che massimizza attacchi forti e passo regolare.
        let lag = Double(best.lag)
        var score = onset, from = [Int](repeating: -1, count: onset.count)
        for i in 0..<onset.count {
            let a = i - Int(lag * 1.8), b = i - Int(lag * 0.6)
            guard b >= 0 else { continue }
            var top = 0.0, index = -1
            for j in max(0, a)...b {
                let r = log(Double(i - j) / lag)
                let s = score[j] - 100 * mean * r * r
                if s > top { top = s; index = j }
            }
            if index >= 0 { score[i] += top; from[i] = index }
        }
        let tail = max(0, onset.count - best.lag)
        var i = (tail..<onset.count).max { score[$0] < score[$1] } ?? 0
        var result: [MediaTime] = []
        while i >= 0 { result.append(.init(seconds: Double(i) * step)); i = from[i] }
        return result.reversed()
    }
}
