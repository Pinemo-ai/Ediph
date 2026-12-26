import Foundation

/// Riconosce l'altezza di una voce o di uno strumento solista (metodo YIN).
public struct PitchDetector: Sendable {
    public let rate: Double
    /// Campioni necessari per ogni lettura.
    public let window: Int
    private let minimumLag: Int, maximumLag: Int

    /// Copre dalle voci di basso (65 Hz) ai sovracuti (1200 Hz).
    public init(rate: Double) {
        self.rate = rate
        minimumLag = max(2, Int(rate / 1200))
        maximumLag = Int(rate / 65)
        window = maximumLag * 3
    }

    /// Frequenza in hertz, o nil se in quel punto non c'è una nota riconoscibile.
    public func frequency(in samples: UnsafeBufferPointer<Float>, at start: Int = 0) -> Double? {
        guard start >= 0, start + window <= samples.count else { return nil }
        let length = window - maximumLag
        var energy: Float = 0
        for i in 0..<length { energy += samples[start + i] * samples[start + i] }
        guard energy / Float(length) > 1e-5 else { return nil }             // silenzio, circa -50 dB

        // Differenza tra il suono e sé stesso spostato, divisa per la sua media: vicina a zero a ogni periodo.
        var sum: Float = 0
        var normalized = [Float](repeating: 1, count: maximumLag + 1)
        for lag in 1...maximumLag {
            var d: Float = 0
            for i in 0..<length {
                let x = samples[start + i] - samples[start + i + lag]
                d += x * x
            }
            sum += d
            normalized[lag] = sum > 0 ? d * Float(lag) / sum : 1
        }
        // Primo minimo abbastanza profondo. La parabola sui tre punti stima la valle vera, che per
        // le note acute cade tra due campioni: senza, si sbaglierebbe d'ottava.
        for lag in minimumLag..<maximumLag {
            let a = Double(normalized[lag - 1]), b = Double(normalized[lag]), c = Double(normalized[lag + 1])
            guard b <= a, b < c else { continue }
            let curve = a - 2 * b + c, side = a - c
            guard b - side * side / (8 * curve) < 0.15 else { continue }
            // Lo stesso suono si ripete anche dopo due, tre, molti periodi: misurarne tanti insieme
            // divide l'errore, che sulle note acute sarebbe di decine di centesimi.
            var period = Double(lag) + min(max(0.5 * side / curve, -0.5), 0.5), count = 2.0
            while period * count < Double(maximumLag - 1) {
                let near = Int((period * count).rounded())
                guard let best = (near - 1...near + 1).filter({ $0 > 0 && $0 < maximumLag }).min(by: { normalized[$0] < normalized[$1] }),
                      normalized[best] < 0.4 else { break }
                let p = Double(normalized[best - 1]), q = Double(normalized[best]), r = Double(normalized[best + 1])
                let bend = p - 2 * q + r
                guard bend > 1e-9 else { break }
                period = (Double(best) + min(max(0.5 * (p - r) / bend, -0.5), 0.5)) / count
                count += 1
            }
            return rate / period
        }
        return nil                  // rumore o consonante
    }

    /// Altezza lungo tutta la registrazione, in semitoni MIDI (69 = La a 440 Hz); 0 dove non si canta.
    public func track(_ samples: [Float], step: Double = 0.02) -> [Float] {
        let hop = max(1, Int(rate * step))
        var raw: [Float] = []
        samples.withUnsafeBufferPointer { s in
            var start = 0
            // Ogni valore descrive il centro della finestra.
            while start < s.count {
                raw.append(frequency(in: s, at: max(0, start - window / 2)).map { Float(Self.midi($0)) } ?? 0)
                start += hop
            }
        }
        return Self.cleaned(raw)
    }

    public static func midi(_ frequency: Double) -> Double { 69 + 12 * log2(frequency / 440) }

    /// Mediana su cinque letture: toglie i salti d'ottava isolati e i suoni troppo brevi per essere note.
    static func cleaned(_ raw: [Float]) -> [Float] {
        guard raw.count > 4 else { return raw }
        return raw.indices.map { i in
            let near = raw[max(0, i - 2)...min(raw.count - 1, i + 2)]
            let sung = near.filter { $0 > 0 }.sorted()
            guard sung.count * 2 > near.count else { return 0 }
            return sung[sung.count / 2]
        }
    }
}

/// Livello che mostra la nota cantata. Vive dentro un testo: stile, posizione e animazioni sono quelli dei testi.
public struct PitchOverlay: Hashable, Codable, Sendable {
    public enum Naming: String, Codable, Sendable, CaseIterable { case italian, english }

    public var step: Double
    public var midi: [Float]
    public var naming = Naming.italian
    public var usesFlats = false
    public var showsOctave = false
    /// Barra dell'intonazione: a sinistra calante, a destra crescente.
    public var showsGauge = true
    /// Traccia degli ultimi secondi cantati.
    public var showsCurve = false
    /// Semitoni da aggiungere, per strumenti traspositori o basi spostate di tono.
    public var transpose = 0
    /// Frequenza del La di riferimento.
    public var tuning = 440.0
    /// Istante della clip in cui comincia l'analisi: cambia quando la clip viene tagliata.
    public var offset = 0.0

    public init(step: Double, midi: [Float]) {
        self.step = step
        self.midi = midi
    }

    public struct Reading: Hashable, Sendable {
        public var note: Int            // semitono MIDI più vicino
        public var cents: Double        // -50...50
        public init(note: Int, cents: Double) { self.note = note; self.cents = cents }
    }

    /// Altezza a un istante, già corretta per accordatura e trasposizione.
    public func pitch(at seconds: Double) -> Double? {
        let i = Int(((seconds - offset) / step).rounded())
        guard midi.indices.contains(i), midi[i] > 0 else { return nil }
        return Double(midi[i]) - 12 * log2(tuning / 440) + Double(transpose)
    }

    public static func reading(_ pitch: Double) -> Reading {
        let note = Int(pitch.rounded())
        return .init(note: note, cents: (pitch - Double(note)) * 100)
    }

    public func name(of note: Int) -> String {
        Self.name(of: note, naming: naming, usesFlats: usesFlats, showsOctave: showsOctave)
    }

    public static func name(of note: Int, naming: Naming, usesFlats: Bool = false, showsOctave: Bool = false) -> String {
        let italian = ["Do", "Re", "Mi", "Fa", "Sol", "La", "Si"], english = ["C", "D", "E", "F", "G", "A", "B"]
        let names = naming == .italian ? italian : english
        let sharp = [0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6], flat = [0, 1, 1, 2, 2, 3, 4, 4, 5, 5, 6, 6]
        let k = ((note % 12) + 12) % 12
        let isAltered = [1, 3, 6, 8, 10].contains(k)
        var text = names[(usesFlats ? flat : sharp)[k]]
        if isAltered { text += usesFlats ? "♭" : "♯" }
        // In Italia il La a 440 Hz è La3, nella numerazione inglese è A4.
        if showsOctave { text += String((note - k) / 12 - (naming == .italian ? 2 : 1)) }
        return text
    }

    /// Quota di tempo cantata entro `tolerance` centesimi di semitono dalla nota più vicina.
    public func accuracy(tolerance: Double = 25) -> Double? {
        let sung = midi.indices.compactMap { pitch(at: Double($0) * step + offset) }
        guard sung.count > 10 else { return nil }
        return Double(sung.filter { abs(Self.reading($0).cents) <= tolerance }.count) / Double(sung.count)
    }
}
