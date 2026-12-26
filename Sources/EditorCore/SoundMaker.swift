import Foundation

/// Suoni originali calcolati sul telefono: basi ritmiche ed effetti sonori. Non contengono
/// registrazioni di altri, quindi si possono pubblicare ovunque.
public enum SoundMaker {
    public static let rate = 44_100.0

    // MARK: Mattoni

    private static let turn = 2 * Double.pi

    private static func noise(_ i: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: i) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 31
        x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 29
        return Double(x % 2_000_001) / 1_000_000 - 1
    }
    private static func frequency(_ note: Int) -> Double { 440 * pow(2, Double(note - 69) / 12) }

    /// Aggiunge un suono al brano. `shape`: valore all'istante t (secondi dall'attacco).
    private static func add(_ out: inout [Float], at start: Double, length: Double, gain: Double, _ shape: (Double, Int) -> Double) {
        let first = max(0, Int(start * rate)), count = Int(length * rate)
        guard first < out.count else { return }
        for i in 0..<min(count, out.count - first) {
            let t = Double(i) / rate
            // Attacco e chiusura di pochi millisecondi: nessuno scatto udibile.
            let edge = min(1, Double(i) / 90, Double(count - i) / 400)
            out[first + i] += Float(shape(t, i) * gain * edge)
        }
    }
    private static func kick(_ o: inout [Float], _ t: Double, _ g: Double) {
        add(&o, at: t, length: 0.34, gain: g) { t, _ in
            // La nota scende in pochi centesimi: è ciò che dà il colpo.
            let phase: Double = 48 * t + 3.46 * (1 - exp(-t * 26))
            return sin(turn * phase) * exp(-t * 9)
        }
    }
    private static func snare(_ o: inout [Float], _ t: Double, _ g: Double) {
        add(&o, at: t, length: 0.2, gain: g) { t, i in
            let body: Double = 0.5 * sin(turn * 190 * t), air: Double = 0.62 * noise(i)
            return (body + air) * exp(-t * 22)
        }
    }
    private static func hat(_ o: inout [Float], _ t: Double, _ g: Double) {
        add(&o, at: t, length: 0.06, gain: g) { t, i in
            let edge: Double = noise(i) - noise(i - 1)
            return edge * 0.6 * exp(-t * 85)
        }
    }
    private static func bells(_ o: inout [Float], _ t: Double, _ g: Double) {
        // Sonagli: parziali alte e non armoniche.
        add(&o, at: t, length: 0.16, gain: g) { t, i in
            let a: Double = sin(turn * 5230 * t), b: Double = sin(turn * 6870 * t), c: Double = sin(turn * 8110 * t)
            let tones: Double = (a + b + c) * 0.22
            return (tones + noise(i) * 0.12) * exp(-t * 32)
        }
    }
    private static func mallet(_ o: inout [Float], _ t: Double, note: Int, _ g: Double, bright: Double) {
        let f = frequency(note)
        add(&o, at: t, length: 1.3, gain: g) { t, _ in
            let low: Double = sin(turn * f * t) * exp(-t * 3.4)
            let high: Double = sin(turn * f * 3.98 * t) * exp(-t * 11)
            return low + bright * 0.4 * high
        }
    }
    private static func pad(_ o: inout [Float], _ t: Double, note: Int, length: Double, _ g: Double) {
        let f = frequency(note)
        add(&o, at: t, length: length, gain: g) { t, _ in
            let swell: Double = min(1, t / 0.35) * min(1, (length - t) / 0.4)
            let a: Double = sin(turn * f * t), b: Double = 0.5 * sin(turn * f * 1.004 * t), c: Double = 0.22 * sin(turn * f * 2 * t)
            return (a + b + c) * 0.55 * swell
        }
    }
    private static func bass(_ o: inout [Float], _ t: Double, note: Int, length: Double, _ g: Double) {
        let f = frequency(note)
        add(&o, at: t, length: length, gain: g) { t, _ in
            let a: Double = sin(turn * f * t), b: Double = 0.35 * sin(turn * 2 * f * t), c: Double = 0.15 * sin(turn * 3 * f * t)
            return (a + b + c) * exp(-t * 2.2)
        }
    }

    // MARK: Basi

    public enum Groove: String, CaseIterable, Hashable, Codable, Sendable {
        case festive, midnight, warm, pop, night, dream, march, lounge
        public var title: String {
            switch self {
            case .festive: "Sonagli"
            case .midnight: "Mezzanotte"
            case .warm: "Camino"
            case .pop: "Passo svelto"
            case .night: "Notte"
            case .dream: "Sospeso"
            case .march: "Impatto"
            case .lounge: "Salotto"
            }
        }
        /// Sedici passi per battuta: x forte, o piano, punto silenzio.
        var kick: String {
            switch self {
            case .festive: "x.......x......."
            case .midnight, .pop: "x...x...x...x..."
            case .night: "x.....x...x....."
            case .march: "x.......x.x....."
            case .lounge: "x.........x....."
            case .warm, .dream: "................"
            }
        }
        var snare: String {
            switch self {
            case .festive, .midnight, .pop, .lounge: "....x.......x..."
            case .night: "........x......o"
            case .march: "....x.......x.oo"
            case .warm, .dream: "................"
            }
        }
        var hat: String {
            switch self {
            case .midnight, .pop: "..x...x...x...x."
            case .night: "x.o.x.oox.o.x.o."
            case .lounge: "x.o.x.o.x.o.x.o."
            case .march: "x...x...x...x..."
            case .festive, .warm, .dream: "................"
            }
        }
        /// Fondamentale e terza (minore o maggiore) dei quattro accordi.
        var chords: [(root: Int, minor: Bool)] {
            switch self {
            case .festive: [(60, false), (57, true), (53, false), (55, false)]
            case .midnight: [(57, true), (53, false), (60, false), (55, false)]
            case .warm: [(53, false), (60, false), (57, true), (55, false)]
            case .pop: [(62, false), (57, false), (59, true), (55, false)]
            case .night: [(57, true), (57, true), (53, false), (52, false)]
            case .dream: [(60, false), (52, true), (53, false), (53, true)]
            case .march: [(50, true), (50, true), (58, false), (57, false)]
            case .lounge: [(55, false), (52, true), (57, true), (50, false)]
            }
        }
        /// Passi dell'arpeggio, come indici nell'accordo.
        var melody: [Int?] {
            switch self {
            case .festive: [0, nil, 1, nil, 2, nil, 3, nil, 2, nil, 1, nil, 2, nil, nil, nil]
            case .midnight, .pop: [0, nil, nil, 2, nil, nil, 1, nil, 3, nil, nil, 2, nil, nil, 1, nil]
            case .warm: [0, nil, nil, nil, 1, nil, 2, nil, 3, nil, nil, nil, 2, nil, nil, nil]
            case .night: [0, nil, nil, nil, nil, nil, 2, nil, nil, nil, nil, nil, 1, nil, nil, nil]
            case .dream: [0, nil, 1, nil, 2, nil, 3, nil, 4, nil, 3, nil, 2, nil, 1, nil]
            case .march: [nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil]
            case .lounge: [0, nil, nil, 1, nil, nil, 2, nil, nil, nil, 3, nil, nil, nil, nil, nil]
            }
        }
    }

    /// Base lunga quanto serve al montaggio, a tempo, con attacco e finale.
    public static func groove(_ g: Groove, bpm: Double, seconds: Double) -> [Float] {
        var out = [Float](repeating: 0, count: max(1, Int(seconds * rate)))
        let step: Double = 60 / bpm / 4, bar: Double = step * 16, bars = Int((seconds / bar).rounded(.up))
        let kicks = Array(g.kick), snares = Array(g.snare), hats = Array(g.hat)
        for b in 0..<bars {
            let t0 = Double(b) * bar, chord = g.chords[b % g.chords.count]
            let third = chord.minor ? 3 : 4, notes = [chord.root, chord.root + third, chord.root + 7, chord.root + 12, chord.root + 12 + third]
            for note in notes.prefix(3) { pad(&out, t0, note: note, length: bar + 0.2, g == .dream || g == .warm ? 0.15 : 0.09) }
            for s in 0..<16 {
                let t = t0 + Double(s) * step
                if kicks[s] != "." { kick(&out, t, kicks[s] == "x" ? 0.62 : 0.35) }
                if snares[s] != "." { snare(&out, t, snares[s] == "x" ? 0.3 : 0.14) }
                if hats[s] != "." { hat(&out, t, hats[s] == "x" ? 0.16 : 0.08) }
                if g == .festive, s % 2 == 0 { bells(&out, t, s % 4 == 0 ? 0.2 : 0.11) }
                if let n = g.melody[s] { mallet(&out, t, note: notes[n] + 12, g == .warm || g == .dream ? 0.2 : 0.15, bright: g == .festive ? 1 : 0.35) }
                if g != .warm, g != .dream, kicks[s] != "." { bass(&out, t, note: chord.root - 24, length: step * 3.4, 0.24) }
            }
        }
        // Finale: mezzo secondo di sfumatura.
        let tail = min(out.count, Int(0.5 * rate))
        for i in 0..<tail { out[out.count - 1 - i] *= Float(Double(i) / Double(tail)) }
        return normalized(out, peak: 0.82)
    }

    // MARK: Effetti

    public enum Effect: String, CaseIterable, Hashable, Codable, Sendable {
        case whoosh, pop, click, shutter, ding, riser, impact, heartbeat, typing, rewind, sparkle, glitch
        public var title: String {
            switch self {
            case .whoosh: "Fruscio"
            case .pop: "Pop"
            case .click: "Clic"
            case .shutter: "Otturatore"
            case .ding: "Campanello"
            case .riser: "Salita"
            case .impact: "Colpo"
            case .heartbeat: "Battito"
            case .typing: "Tastiera"
            case .rewind: "Riavvolgi"
            case .sparkle: "Scintillio"
            case .glitch: "Disturbo"
            }
        }
        public var seconds: Double {
            switch self {
            case .pop, .click: 0.18
            case .shutter: 0.24
            case .whoosh, .glitch: 0.55
            case .typing: 1.0
            case .rewind: 0.9
            case .ding, .sparkle, .impact, .heartbeat: 1.4
            case .riser: 2.0
            }
        }
    }

    public static func effect(_ e: Effect) -> [Float] {
        let length = e.seconds
        var out = [Float](repeating: 0, count: Int(length * rate))
        /// Rumore filtrato: `cut` da 0 (cupo) a 1 (aperto) nel tempo.
        func air(_ gain: Double, cut: (Double) -> Double, level: (Double) -> Double) {
            var low = 0.0, band = 0.0
            for i in out.indices {
                let x = Double(i) / Double(out.count), k: Double = min(max(cut(x), 0.005), 0.9)
                low += k * (noise(i) - low)
                band += 0.08 * (low - band)
                out[i] += Float((low - band) * level(x) * gain)
            }
        }
        switch e {
        case .whoosh: air(1.4, cut: { 0.04 + 0.5 * pow(sin($0 * .pi), 2) }, level: { pow(sin($0 * .pi), 1.6) })
        case .riser: air(1.0, cut: { 0.02 + 0.6 * $0 * $0 }, level: { $0 * $0 })
            add(&out, at: 0, length: length, gain: 0.25) { t, _ in
                let phase: Double = 180 * t + 160 * t * t
                return sin(turn * phase) * t / 2
            }
        case .rewind: air(0.7, cut: { 0.2 + 0.3 * abs(sin($0 * 60)) }, level: { 0.5 + 0.5 * abs(sin($0 * 44)) })
            add(&out, at: 0, length: length, gain: 0.2) { t, _ in
                let phase: Double = 500 * t + 900 * t * t
                return sin(turn * phase)
            }
        case .pop: add(&out, at: 0, length: length, gain: 0.9) { t, _ in
                let phase: Double = 420 * t + 1600 * t * t
                return sin(turn * phase) * exp(-t * 34)
            }
        case .click: add(&out, at: 0, length: 0.05, gain: 0.8) { t, i in
                let tone: Double = sin(turn * 2300 * t)
                return (noise(i) * 0.5 + tone) * exp(-t * 170)
            }
        case .shutter:
            for (t, g) in [(0.0, 0.8), (0.09, 0.6)] { add(&out, at: t, length: 0.08, gain: g) { t, i in noise(i) * exp(-t * 90) } }
        case .ding: mallet(&out, 0, note: 88, 0.6, bright: 1); mallet(&out, 0.002, note: 95, 0.25, bright: 0.5)
        case .impact: kick(&out, 0, 1)
            add(&out, at: 0, length: length, gain: 0.5) { t, i in noise(i / 6) * exp(-t * 5) }
        case .heartbeat: for t in [0.0, 0.26] { kick(&out, t, t == 0 ? 0.9 : 0.6) }
        case .typing:
            for k in 0..<8 {
                let start: Double = Double(k) * 0.12 + 0.02 * abs(noise(k)), gain: Double = 0.55 + 0.2 * noise(k + 40)
                add(&out, at: start, length: 0.04, gain: gain) { t, i in noise(i + k * 977) * exp(-t * 130) }
            }
        case .sparkle: for (k, n) in [84, 88, 91, 96, 100].enumerated() { mallet(&out, Double(k) * 0.07, note: n, 0.3, bright: 0.8) }
        case .glitch:
            for k in 0..<9 {
                let f: Double = 180 + 900 * abs(noise(k * 7))
                add(&out, at: Double(k) * 0.055, length: 0.04, gain: 0.5) { t, _ in sin(turn * f * t) > 0 ? 1 : -1 }
            }
        }
        // Chiusura morbida anche per ciò che finisce al massimo.
        let tail = min(out.count, 260)
        for i in 0..<tail { out[out.count - 1 - i] *= Float(i) / Float(tail) }
        return normalized(out, peak: 0.8)
    }

    private static func normalized(_ x: [Float], peak: Float) -> [Float] {
        let top = x.reduce(Float(0)) { max($0, abs($1)) }
        return top > 0 ? x.map { $0 * peak / top } : x
    }

    /// File WAV mono a 16 bit.
    public static func wav(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func put32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2), hertz = UInt32(rate)
        data.append(contentsOf: Array("RIFF".utf8)); put32(36 + bytes); data.append(contentsOf: Array("WAVEfmt ".utf8))
        put32(16); put16(1); put16(1); put32(hertz); put32(hertz * 2); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(bytes)
        for s in samples { put16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        return data
    }
}
