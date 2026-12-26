import Foundation

// MARK: - Tracce

extension Project {
    /// Cambia silenzio, visibilità o blocco. Funziona anche su una traccia bloccata: serve a sbloccarla.
    public mutating func updateTrack(_ id: Track.ID, _ change: (inout Track) -> Void) throws {
        guard let t = tracks.firstIndex(where: { $0.id == id }) else { throw EditError.incompatibleTrack }
        change(&tracks[t])
    }

    /// Porta un livello sopra o sotto quello vicino. La traccia principale resta in fondo, l'audio a parte.
    public mutating func moveTrack(_ id: Track.ID, up: Bool) throws {
        guard let t = tracks.firstIndex(where: { $0.id == id }) else { throw EditError.incompatibleTrack }
        let other = up ? t + 1 : t - 1
        guard tracks.indices.contains(other), !tracks[t].isMagnetic, !tracks[other].isMagnetic,
              tracks[t].kind != .audio, tracks[other].kind != .audio else { throw EditError.incompatibleTrack }
        tracks.swapAt(t, other)
    }

    // MARK: - Audio elaborato

    /// Assegna alla clip il file audio elaborato. Se l'audio è dentro un video, prima lo separa.
    /// Restituisce la clip audio risultante.
    @discardableResult
    public mutating func useProcessedAudio(_ asset: MediaAsset, for id: Clip.ID) throws -> Clip.ID {
        guard let clip = clip(id), let reference = clip.media else { throw EditError.noAudio }
        media[asset.id] = asset
        var target = id
        if media[reference.assetID]?.kind == .video { target = try detachAudio(id) }
        try update(target) {
            guard var m = $0.media else { return }
            m.assetID = asset.id
            $0.content = .media(m)
        }
        return target
    }

    /// Torna al suono originale.
    public mutating func restoreOriginalAudio(_ id: Clip.ID) throws {
        guard let current = clip(id)?.media?.assetID, let original = media[current]?.originalID else { return }
        try update(id) {
            guard var m = $0.media else { return }
            m.assetID = original
            $0.content = .media(m)
        }
    }

    // MARK: - Montaggio a tempo

    /// Battiti di una clip musicale in tempo timeline.
    public func beats(of id: Clip.ID) -> [MediaTime] {
        guard let clip = clip(id), let m = clip.media, let beats = media[m.assetID]?.beats else { return [] }
        return beats.compactMap { beat in
            guard m.sourceRange.contains(beat) else { return nil }
            return clip.timelineSpan(ofSource: .init(start: beat, duration: .init(ticks: 1)))?.start
        }
    }

    /// Accorcia le clip principali perché ogni stacco cada su un battito.
    ///
    /// `every`: un taglio ogni quanti battiti. Di ogni clip si tiene la parte centrale, che di
    /// solito contiene l'azione. Una clip troppo breve finisce sull'ultimo battito che riesce a
    /// raggiungere; se non ne raggiunge nessuno resta intera. Le transizioni si tolgono: anticiperebbero lo stacco.
    public mutating func cutToBeats(of music: Clip.ID, every: Int) throws {
        let beats = beats(of: music)
        guard beats.count > 1, every > 0 else { throw EditError.noAudio }
        guard let t = tracks.firstIndex(where: \.isMagnetic) else { throw EditError.incompatibleTrack }
        guard !tracks[t].isLocked else { throw EditError.trackLocked }
        let minimum = MediaTime(seconds: 0.2)
        var cursor = MediaTime.zero
        for c in tracks[t].clips.indices {
            var clip = tracks[t].clips[c]
            clip.transitionIn = nil
            clip.start = cursor
            let after = beats.enumerated().filter { $0.element >= cursor + minimum }
            let reachable = after.filter { $0.element <= clip.span.end }
            // Tra i battiti raggiungibili preferisce quelli "forti" della griglia scelta.
            let strong = reachable.first { $0.offset % every == 0 }
            if let end = (strong ?? reachable.last)?.element, end < clip.span.end {
                let excess = clip.duration - (end - cursor)
                let head = clip.media == nil ? .zero : excess.scaled(by: 0.5)
                if head > .zero, let right = try? clip.split(atLocal: head).1 {
                    let id = clip.id, link = clip.linkID
                    clip = right
                    clip.id = id
                    clip.linkID = link
                    // L'audio separato segue il taglio di testa, restando in sincrono.
                    if let link { shiftLinked(link, excluding: id, by: -head) }
                }
                clip.start = cursor
                if let left = try? clip.split(atLocal: end - cursor).0 { clip = left }
            }
            let old = tracks[t].clips[c].start
            if let link = clip.linkID { shiftLinked(link, excluding: clip.id, by: cursor - old) }
            tracks[t].clips[c] = clip
            cursor = clip.span.end
        }
        normalize()
    }
}

// MARK: - Inquadratura automatica

/// Posizione di un soggetto nel tempo, in frazioni dell'immagine raddrizzata (origine in alto a sinistra).
public struct SubjectSample: Hashable, Sendable {
    public var time: MediaTime          // relativo all'inizio della clip
    public var center: Vec2
    public init(time: MediaTime, center: Vec2) { self.time = time; self.center = center }
}

public enum Reframe {
    /// Media pesata con campana gaussiana: toglie il tremolio senza ritardare il movimento.
    public static func smooth(_ samples: [SubjectSample], radius: Double) -> [SubjectSample] {
        guard radius > 0 else { return samples }
        // I campioni sono in ordine: basta guardare i vicini, anche in video molto lunghi.
        var first = 0
        return samples.map { s in
            var sum = Vec2.zero, weight = 0.0
            while (s.time - samples[first].time).seconds >= radius * 3 { first += 1 }
            for o in samples[first...] {
                let d = (o.time - s.time).seconds / radius
                guard d < 3 else { break }
                let w = exp(-0.5 * d * d)
                sum.x += o.center.x * w
                sum.y += o.center.y * w
                weight += w
            }
            return .init(time: s.time, center: Vec2(sum.x / weight, sum.y / weight))
        }
    }

    /// Tiene solo i punti che servono (Ramer-Douglas-Peucker): pochi keyframe, facili da ritoccare.
    public static func simplify(_ samples: [SubjectSample], tolerance: Double) -> [SubjectSample] {
        guard samples.count > 2 else { return samples }
        var keep = Set([0, samples.count - 1]), stack = [(0, samples.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let span = Double((samples[b].time - samples[a].time).ticks)
            var worst = (index: a, error: 0.0)
            for i in (a + 1)..<b {
                let t = span > 0 ? Double((samples[i].time - samples[a].time).ticks) / span : 0
                let p = Vec2.interpolate(samples[a].center, samples[b].center, t)
                let e = hypot(p.x - samples[i].center.x, p.y - samples[i].center.y)
                if e > worst.error { worst = (i, e) }
            }
            if worst.error > tolerance {
                keep.insert(worst.index)
                stack.append((a, worst.index))
                stack.append((worst.index, b))
            }
        }
        return keep.sorted().map { samples[$0] }
    }

    /// Scala con cui un'immagine riempie il canvas, rispetto a quella che la mostra intera.
    public static func fillScale(source: Double, canvas: Double) -> Double { max(source / canvas, canvas / source) }
}

extension Clip {
    /// Riempie il canvas e tiene il soggetto al centro, senza mai scoprire i bordi.
    /// `sourceAspect` e `canvasAspect`: larghezza/altezza, con il video già raddrizzato.
    public mutating func reframe(_ samples: [SubjectSample], sourceAspect: Double, canvasAspect: Double) {
        guard !samples.isEmpty, sourceAspect > 0, canvasAspect > 0 else { return }
        let scale = Reframe.fillScale(source: sourceAspect, canvas: canvasAspect)
        // Misura dell'immagine sul canvas (1 = tutto il canvas) quando lo riempie.
        let size = Vec2(max(1, sourceAspect / canvasAspect), max(1, canvasAspect / sourceAspect))
        let steady = Reframe.smooth(samples, radius: 0.5).map { s -> SubjectSample in
            let limit = Vec2((size.x - 1) / 2, (size.y - 1) / 2)
            return .init(time: s.time, center: Vec2(min(max((0.5 - s.center.x) * size.x, -limit.x), limit.x),
                                                    min(max((0.5 - s.center.y) * size.y, -limit.y), limit.y)))
        }
        let path = Reframe.simplify(steady, tolerance: 0.012)
        transform.rotation = .init(0)
        transform.scale = .init(scale)
        let first = path[0].center
        // Soggetto fermo: basta una posizione, senza keyframe.
        if path.allSatisfy({ hypot($0.center.x - first.x, $0.center.y - first.y) < 0.012 }) {
            transform.position = .init(first)
        } else {
            transform.position = .init(first, keyframes: path.map { .init(time: $0.time, value: $0.center, easing: .linear) })
        }
    }

    /// Dove cade sul canvas (0...1) un punto dell'immagine raddrizzata di questa clip.
    public func canvasPoint(ofImage p: Vec2, at time: MediaTime, sourceAspect: Double, canvasSize: Vec2) -> Vec2? {
        let size = Vec2(1000 * sourceAspect, 1000)
        return canvasToSourceUV(at: time, sourceSize: size, preferred: .identity, canvasSize: canvasSize)?.inverse?.apply(p)
    }

    /// Il punto dell'immagine che sta sotto un punto del canvas.
    public func imagePoint(underCanvas p: Vec2, at time: MediaTime, sourceAspect: Double, canvasSize: Vec2) -> Vec2? {
        let size = Vec2(1000 * sourceAspect, 1000)
        return canvasToSourceUV(at: time, sourceSize: size, preferred: .identity, canvasSize: canvasSize)?.apply(p)
    }

    /// Fa seguire a questo livello un percorso sul canvas (in tempo timeline), conservando la distanza iniziale.
    public mutating func follow(_ path: [(time: MediaTime, point: Vec2)]) {
        guard let first = path.first else { return }
        let origin = transform.position.value(at: first.time - start)
        let samples = path.map { SubjectSample(time: $0.time - start, center: Vec2(origin.x + $0.point.x - first.point.x,
                                                                                   origin.y + $0.point.y - first.point.y)) }
        let clean = Reframe.simplify(Reframe.smooth(samples, radius: 0.08), tolerance: 0.004)
        transform.position = .init(origin, keyframes: clean.map { .init(time: $0.time, value: $0.center, easing: .linear) })
    }

    /// Toglie animazioni e spostamenti, lasciando il livello com'era appena aggiunto.
    public mutating func resetTransform() {
        transform = ClipTransform()
        if opacity.isAnimated { opacity = .init(1) }
    }
}
