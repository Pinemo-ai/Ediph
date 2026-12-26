import Foundation

// MARK: - Suono elaborato

/// Tutto ciò che si può fare al suono di una clip. Si parte sempre dal file originale,
/// quindi cambiare idea non somma le perdite di qualità.
public struct SoundRecipe: Hashable, Codable, Sendable {
    /// Centro delle bande dell'equalizzatore, in hertz.
    public static let bands: [Double] = [60, 170, 350, 1000, 3500, 10_000]

    public var effect: VoiceEffect?
    /// Guadagno di ogni banda in decibel, da -12 a 12.
    public var equalizer: [Double]
    /// Karaoke: quanto resta della voce del brano. nil = brano intatto, 0 = solo base.
    public var voiceLevel: Double?

    public init(effect: VoiceEffect? = nil, equalizer: [Double] = [], voiceLevel: Double? = nil) {
        self.effect = effect
        self.equalizer = equalizer.count == Self.bands.count ? equalizer : Array(repeating: 0, count: Self.bands.count)
        self.voiceLevel = voiceLevel
    }

    public var isNeutral: Bool { effect == nil && voiceLevel == nil && equalizer.allSatisfy { abs($0) < 0.05 } }

    public static let presets: [(title: String, gains: [Double])] = [
        ("Piatto", [0, 0, 0, 0, 0, 0]), ("Bassi", [7, 5, 1, 0, 0, 0]), ("Voce chiara", [-6, -3, -1, 2, 4, 1]),
        ("Brillante", [0, 0, -1, 1, 3, 6]), ("Caldo", [2, 3, 2, 0, -2, -3]), ("Festa", [6, 3, -2, -1, 3, 5]),
        ("Radio", [-12, -5, 3, 5, 2, -8]),
    ]
}

extension MediaAsset {
    public var soundRecipe: SoundRecipe { sound ?? SoundRecipe(effect: voiceEffect) }
}

// MARK: - Regolazioni fini nel tempo

extension Project {
    /// Anticipa (`delta` < 0) o ritarda la musica dentro la sua clip, anche di un millesimo di secondo.
    ///
    /// La clip resta dov'è: scorre il contenuto. Solo quando il file finisce si accorcia il bordo,
    /// perché oltre non c'è suono da mostrare.
    public mutating func nudgeAudio(_ id: Clip.ID, by delta: MediaTime) throws {
        guard let p = path(of: id) else { throw EditError.clipNotFound }
        guard !tracks[p.track].isLocked else { throw EditError.trackLocked }
        var clip = tracks[p.track].clips[p.clip]
        guard tracks[p.track].kind == .audio, clip.speed.isConstant, var m = clip.media,
              let total = media[m.assetID]?.duration else { throw EditError.incompatibleTrack }
        let k = clip.speed.average, frame = MediaTime(seconds: 0.02)
        let end = clip.span.end
        var first = m.sourceRange.start - delta.scaled(by: k)
        if first < .zero {
            // Manca suono in testa: la clip comincia più tardi.
            let late = (-first).scaled(by: 1 / k)
            guard (clip.duration - late) > frame else { throw EditError.outsideClip }
            clip = clip.shiftingKeyframes(by: -late)
            clip.start += late
            clip.duration = clip.duration - late
            first = .zero
        }
        // Se invece il file finisce prima, si accorcia la coda.
        let available = (total - first).scaled(by: 1 / k)
        guard available > frame else { throw EditError.outsideClip }
        clip.duration = min(end - clip.start, available)
        m.sourceRange = .init(start: first, duration: min(clip.duration.scaled(by: k), total - first))
        clip.content = .media(m)
        tracks[p.track].clips[p.clip] = clip
        normalize()
    }

    /// Porta una musica a durare quanto si vuole cambiandone la velocità; il tono non cambia.
    public mutating func fit(_ id: Clip.ID, to duration: MediaTime) throws {
        guard let source = clip(id)?.media?.sourceRange.duration, duration > .zero else { throw EditError.incompatibleTrack }
        let speed = Double(source.ticks) / Double(duration.ticks)
        guard SpeedCurve.allowed.contains(speed) else { throw EditError.outsideClip }
        try setSpeed(.constant(speed), for: id)
    }

    /// Cambia velocità solo a un breve tratto, a partire da `time`. Restituisce la clip del tratto.
    @discardableResult
    public mutating func changeSpeed(of id: Clip.ID, from time: MediaTime, length: MediaTime, to speed: Double) throws -> Clip.ID {
        guard let target = clip(id), target.media != nil else { throw EditError.incompatibleTrack }
        guard time >= target.start, length > .zero, target.span.end > time else { throw EditError.outsideClip }
        let end = min(time + length, target.span.end)
        // Prima la coda, poi la testa: gli istanti a sinistra del taglio non si spostano.
        if end < target.span.end { _ = try split(id, at: end) }
        let part = time > target.start ? try split(id, at: time) : id
        guard let piece = clip(part) else { throw EditError.clipNotFound }
        let before = piece.duration, average = piece.speed.average
        guard let path = path(of: part) else { throw EditError.clipNotFound }
        let isMagnetic = tracks[path.track].isMagnetic, trackID = tracks[path.track].id
        let after = before.scaled(by: average / speed)
        if !isMagnetic, after != before {
            // Le tracce libere non si ricompattano da sole: il resto va spostato di quanto cambia la durata.
            let limit = piece.span.end
            for c in tracks[path.track].clips.indices where tracks[path.track].clips[c].start >= limit {
                tracks[path.track].clips[c].start += after - before
            }
        }
        try setSpeed(.constant(speed), for: part)
        if let t = tracks.firstIndex(where: { $0.id == trackID }) { tracks[t].clips.sort { $0.start < $1.start } }
        return part
    }
}

// MARK: - Allineamento automatico

/// Trova lo stesso suono in due registrazioni: per esempio il brano che si sente nel video
/// mentre si canta in playback, e il file pulito della canzone.
public enum AudioAligner {
    public struct Match: Hashable, Sendable {
        /// L'istante `t` del riferimento corrisponde a `t + offset` del brano.
        public var offset: Double
        /// Quanto il risultato stacca dalle alternative: sotto 1,3 è un tirare a indovinare.
        public var confidence: Double
        public var isReliable: Bool { confidence >= 1.3 }
    }

    public static func match(reference: [Float], target: [Float], rate: Double) -> Match? {
        let hop = max(1, Int(rate * 0.01)), step = Double(hop) / rate
        let a = onsets(reference, hop: hop), b = onsets(target, hop: hop)
        guard a.count >= 200, b.count >= 200 else { return nil }          // servono almeno due secondi

        // Primo passaggio sugli attacchi, che sopravvivono a microfono, eco e rumore.
        let least = min(200, min(a.count, b.count))
        var scores = [Float](repeating: 0, count: a.count + b.count - 2 * least + 1)
        let first = least - a.count
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for s in scores.indices {
                    let lag = first + s                                       // a[i] con b[i + lag]
                    let from = max(0, -lag), to = min(a.count, b.count - lag)
                    var sum: Float = 0
                    for i in from..<to { sum += a[i] * b[i + lag] }
                    // Le sovrapposizioni brevi danno punteggi alti per caso: si penalizzano.
                    scores[s] = sum / Float(to - from + 300)
                }
            }
        }
        guard let top = scores.indices.max(by: { scores[$0] < scores[$1] }), scores[top] > 0 else { return nil }
        let rival = scores.indices.filter { abs($0 - top) > 12 }.map { scores[$0] }.max() ?? 0
        let confidence = Double(scores[top]) / Double(max(rival, scores[top] * 0.01))
        let coarse = first + top

        // Secondo passaggio sui campioni: dal centesimo al decimo di millesimo.
        let from = max(0, -coarse), to = min(a.count, b.count - coarse)
        let window = min(400, to - from)
        var best = from, power: Float = -1, running: Float = 0
        for i in from..<to {
            running += a[i] * a[i]
            if i - from >= window { running -= a[i - window] * a[i - window] }
            if i - from >= window - 1, running > power { power = running; best = i - window + 1 }
        }
        let start = best * hop, count = min(window * hop, reference.count - start)
        var fine = (score: -Float.infinity, shift: 0)
        reference.withUnsafeBufferPointer { r in
            target.withUnsafeBufferPointer { t in
                for shift in -(hop * 3 / 2)...(hop * 3 / 2) {
                    let base = start + coarse * hop + shift
                    guard base >= 0, base + count <= t.count else { continue }
                    var sum: Float = 0
                    for i in 0..<count { sum += r[start + i] * t[base + i] }
                    if sum > fine.score { fine = (sum, shift) }
                }
            }
        }
        return .init(offset: Double(coarse) * step + Double(fine.shift) / rate, confidence: confidence)
    }

    /// Crescita di energia ogni centesimo di secondo, a media nulla e ampiezza normalizzata.
    private static func onsets(_ x: [Float], hop: Int) -> [Float] {
        var energy: [Float] = []
        for start in stride(from: 0, to: max(0, x.count - hop + 1), by: hop) {
            var sum: Float = 0
            for i in start..<(start + hop) { sum += x[i] * x[i] }
            energy.append(log(1e-7 + sum / Float(hop)))
        }
        guard energy.count > 1 else { return [] }
        var flux: [Float] = [0]
        for i in 1..<energy.count { flux.append(min(max(0, energy[i] - energy[i - 1]), 4)) }
        let mean = flux.reduce(0, +) / Float(flux.count)
        let deviation = (flux.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(flux.count)).squareRoot()
        guard deviation > 1e-6 else { return [] }
        return flux.map { ($0 - mean) / deviation }
    }
}

extension Project {
    /// Di quanto spostare la musica perché coincida con il suono di `video`. Le velocità devono essere normali.
    public func nudge(aligning music: Clip.ID, to video: Clip.ID, offset: Double) -> MediaTime? {
        guard let a = clip(music), let b = clip(video), let ma = a.media, let mb = b.media,
              a.speed.isNormal, b.speed.isNormal else { return nil }
        let wanted = mb.sourceRange.start + (a.start - b.start) + MediaTime(seconds: offset)
        return ma.sourceRange.start - wanted
    }
}
