import Foundation

public enum EditError: Error, Equatable, Sendable {
    case clipNotFound
    case trackLocked
    case outsideClip
    case noAudio
    case incompatibleTrack
}

public struct ClipPath: Hashable, Sendable {
    public var track: Int
    public var clip: Int
}

// MARK: - Operazioni sulla singola clip (pure, senza effetti sulla timeline)

extension Clip {
    /// Tempo del file sorgente mostrato a `local` (tempo relativo alla clip).
    public func sourceTime(atLocal local: MediaTime) -> MediaTime? {
        guard let media, duration > .zero else { return nil }
        let x = Double(local.ticks) / Double(duration.ticks)
        return media.sourceRange.start
            + media.sourceRange.duration.scaled(by: speed.integral(x) / speed.average)
    }

    func shiftingKeyframes(by delta: MediaTime) -> Clip {
        var c = self
        c.opacity = opacity.shifted(by: delta)
        c.volume = volume.shifted(by: delta)
        c.transform.position = transform.position.shifted(by: delta)
        c.transform.scale = transform.scale.shifted(by: delta)
        c.transform.rotation = transform.rotation.shifted(by: delta)
        for i in c.effects.indices {
            c.effects[i].parameters = c.effects[i].parameters.mapValues { $0.shifted(by: delta) }
        }
        if case .text(var text) = content {
            for i in text.words.indices { text.words[i].span.start += delta }
            text.pitch?.offset += delta.seconds
            c.content = .text(text)
        }
        return c
    }

    func split(atLocal cut: MediaTime) throws -> (Clip, Clip) {
        guard cut > .zero, cut < duration else { throw EditError.outsideClip }
        let x = Double(cut.ticks) / Double(duration.ticks)
        var left = self
        var right = shiftingKeyframes(by: -cut)
        right.id = UUID()
        right.transitionIn = nil
        left.duration = cut
        right.start = start + cut
        right.duration = duration - cut
        (left.speed, right.speed) = speed.split(at: x)
        if var a = media, let cutSource = sourceTime(atLocal: cut) {
            var b = a
            a.sourceRange = .init(from: a.sourceRange.start, to: cutSource)
            b.sourceRange = .init(from: cutSource, to: b.sourceRange.end)
            left.content = .media(a)
            right.content = .media(b)
        }
        return (left, right)
    }

    /// Quanto la clip può allungarsi (in tempo timeline) prima di finire il materiale.
    /// Con una rampa di velocità l'allungamento è escluso: la curva andrebbe ridefinita.
    func headroom(assetDuration: MediaTime?) -> (before: MediaTime, after: MediaTime) {
        guard let media, let assetDuration else {
            return (.init(ticks: .max / 4), .init(ticks: .max / 4))   // testo, sticker, immagini
        }
        guard speed.isConstant else { return (.zero, .zero) }
        let k = 1 / speed.average
        return (media.sourceRange.start.scaled(by: k),
                max(.zero, assetDuration - media.sourceRange.end).scaled(by: k))
    }

    /// `delta` > 0 accorcia dall'inizio, < 0 allunga. `start` si sposta di conseguenza.
    func trimmingStart(by delta: MediaTime, assetDuration: MediaTime?, minimum: MediaTime) -> Clip {
        let d = delta.clamped(-headroom(assetDuration: assetDuration).before, max(.zero, duration - minimum))
        if d > .zero, var right = try? split(atLocal: d).1 {
            right.id = id
            right.transitionIn = transitionIn
            return right
        }
        guard d < .zero else { return self }
        var c = shiftingKeyframes(by: -d)
        c.start += d
        c.duration = duration - d
        if var m = media {
            let extra = (-d).scaled(by: speed.average)
            m.sourceRange = .init(from: max(.zero, m.sourceRange.start - extra), to: m.sourceRange.end)
            c.content = .media(m)
        }
        return c
    }

    func trimmingEnd(by delta: MediaTime, assetDuration: MediaTime?, minimum: MediaTime) -> Clip {
        let d = delta.clamped(min(.zero, minimum - duration), headroom(assetDuration: assetDuration).after)
        if d < .zero, let left = try? split(atLocal: duration + d).0 { return left }
        guard d > .zero else { return self }
        var c = self
        c.duration = duration + d
        if var m = media {
            m.sourceRange.duration += d.scaled(by: speed.average)
            c.content = .media(m)
        }
        return c
    }
}

// MARK: - Operazioni sul progetto

extension Track.Kind {
    /// Ordine di sovrapposizione, dal basso verso l'alto.
    var rank: Int {
        switch self {
        case .main: 0
        case .overlay: 1
        case .adjustment: 2
        case .sticker: 3
        case .text: 4
        case .audio: 5
        }
    }
}

extension Project {
    public func path(of id: Clip.ID) -> ClipPath? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) { return .init(track: t, clip: c) }
        }
        return nil
    }

    public func clip(_ id: Clip.ID) -> Clip? {
        path(of: id).map { tracks[$0.track].clips[$0.clip] }
    }

    /// Modifica i parametri di una clip (colore, volume, keyframe...).
    public mutating func update(_ id: Clip.ID, _ change: (inout Clip) -> Void) throws {
        let p = try editablePath(id)
        change(&tracks[p.track].clips[p.clip])
    }

    private func editablePath(_ id: Clip.ID) throws -> ClipPath {
        guard let p = path(of: id) else { throw EditError.clipNotFound }
        guard !tracks[p.track].isLocked else { throw EditError.trackLocked }
        return p
    }

    /// Durata utile del file, o nil se il contenuto non ha un limite (testo, immagini).
    private func assetDuration(_ clip: Clip) -> MediaTime? {
        guard let m = clip.media, let asset = media[m.assetID], asset.kind != .image else { return nil }
        return asset.duration
    }

    // Inserimento -------------------------------------------------------------

    public mutating func appendToMain(_ clip: Clip) {
        let t = tracks.firstIndex { $0.kind == .main } ?? {
            tracks.insert(Track(kind: .main), at: 0)
            return 0
        }()
        tracks[t].clips.append(clip)
        normalize()
    }

    /// Inserisce su una traccia libera del tipo richiesto; se non c'è, la crea.
    public mutating func place(_ clip: Clip, onKind kind: Track.Kind) {
        if let t = tracks.firstIndex(where: { track in
            track.kind == kind && !track.isLocked && !track.clips.contains { $0.span.overlaps(clip.span) }
        }) {
            tracks[t].clips.append(clip)
            tracks[t].clips.sort { $0.start < $1.start }
        } else {
            // I testi stanno sopra i video sovrapposti, l'audio in fondo all'elenco.
            let index = tracks.firstIndex { $0.kind.rank > kind.rank } ?? tracks.count
            tracks.insert(Track(kind: kind, clips: [clip]), at: index)
        }
    }

    /// Inserisce sulla traccia principale: dopo `previous` se indicata, altrimenti dopo la clip
    /// sotto il cursore. Con il cursore all'inizio si aggiunge in coda.
    public mutating func insertIntoMain(_ clip: Clip, at time: MediaTime, after previous: Clip.ID? = nil) {
        guard let t = tracks.firstIndex(where: \.isMagnetic) else { return appendToMain(clip) }
        let clips = tracks[t].clips
        let index = clips.firstIndex { $0.id == previous }.map { $0 + 1 }
            ?? (time == .zero ? clips.count : clips.filter { $0.start < time }.count)
        tracks[t].clips.insert(clip, at: index)
        normalize()
    }

    /// Copia la clip: subito dopo l'originale, o su una traccia libera.
    @discardableResult
    public mutating func duplicate(_ id: Clip.ID) throws -> Clip.ID {
        let p = try editablePath(id)
        var copy = tracks[p.track].clips[p.clip]
        copy.id = UUID()
        copy.linkID = nil
        copy.transitionIn = nil
        if tracks[p.track].isMagnetic {
            tracks[p.track].clips.insert(copy, at: p.clip + 1)
        } else {
            copy.start = copy.span.end
            place(copy, onKind: tracks[p.track].kind)
        }
        normalize()
        return copy.id
    }

    /// Porta una clip dalla traccia principale a una sovrapposta (picture-in-picture), o viceversa.
    public mutating func toggleOverlay(_ id: Clip.ID) throws {
        let p = try editablePath(id)
        var clip = tracks[p.track].clips[p.clip]
        let kind = tracks[p.track].kind
        guard clip.media != nil, kind == .main || kind == .overlay else { throw EditError.incompatibleTrack }
        tracks[p.track].clips.remove(at: p.clip)
        clip.transitionIn = nil
        if kind == .main {
            if !clip.transform.scale.isAnimated { clip.transform.scale.base *= 0.4 }
            place(clip, onKind: .overlay)
        } else {
            if !clip.transform.scale.isAnimated { clip.transform.scale.base = 1 }
            clip.transform.position = .init(.zero)
            let main = tracks.firstIndex { $0.kind == .main } ?? 0
            let index = tracks[main].clips.filter { $0.start + $0.duration.scaled(by: 0.5) <= clip.start }.count
            tracks[main].clips.insert(clip, at: index)
        }
        tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        normalize()
    }

    // Taglio ------------------------------------------------------------------

    /// Divide la clip; se ha audio separato nello stesso punto, divide anche quello.
    @discardableResult
    public mutating func split(_ id: Clip.ID, at time: MediaTime) throws -> Clip.ID {
        _ = try editablePath(id)
        guard let target = clip(id), time > target.start, time < target.span.end else {
            throw EditError.outsideClip
        }
        let link = target.linkID
        let newLink = link.map { _ in UUID() }
        var result = id
        for t in tracks.indices where !tracks[t].isLocked {
            for c in tracks[t].clips.indices.reversed() {
                let current = tracks[t].clips[c]
                guard current.id == id || (link != nil && current.linkID == link) else { continue }
                if time > current.start, time < current.span.end {
                    var (left, right) = try current.split(atLocal: time - current.start)
                    left.linkID = link
                    right.linkID = newLink
                    tracks[t].clips.replaceSubrange(c...c, with: [left, right])
                    if current.id == id { result = right.id }
                } else if current.start >= time {
                    tracks[t].clips[c].linkID = newLink
                }
            }
        }
        normalize()
        return result
    }

    // Trim --------------------------------------------------------------------

    /// Sposta il bordo iniziale. Sulla traccia principale le clip seguenti scorrono (ripple).
    public mutating func trimStart(_ id: Clip.ID, by delta: MediaTime) throws {
        let p = try editablePath(id)
        let clip = tracks[p.track].clips[p.clip]
        var d = delta
        if !tracks[p.track].isMagnetic {
            let floor = p.clip > 0 ? tracks[p.track].clips[p.clip - 1].span.end : .zero
            d = max(d, floor - clip.start)
        }
        var trimmed = clip.trimmingStart(by: d, assetDuration: assetDuration(clip),
                                         minimum: canvas.frameRate.frameDuration)
        // La testa tagliata non deve trascinare con sé l'audio collegato.
        let removed = trimmed.start - clip.start
        if tracks[p.track].isMagnetic { trimmed.start = clip.start }
        tracks[p.track].clips[p.clip] = trimmed
        if tracks[p.track].isMagnetic, let link = clip.linkID {
            shiftLinked(link, excluding: id, by: -removed)
        }
        normalize()
    }

    /// Sposta il bordo finale. Su una clip audio collegata produce il taglio a L.
    public mutating func trimEnd(_ id: Clip.ID, by delta: MediaTime) throws {
        let p = try editablePath(id)
        let clip = tracks[p.track].clips[p.clip]
        var d = delta
        if !tracks[p.track].isMagnetic, p.clip + 1 < tracks[p.track].clips.count {
            d = min(d, tracks[p.track].clips[p.clip + 1].start - clip.span.end)
        }
        tracks[p.track].clips[p.clip] = clip.trimmingEnd(
            by: d, assetDuration: assetDuration(clip), minimum: canvas.frameRate.frameDuration)
        normalize()
    }

    // Cancellazione e spostamento ----------------------------------------------

    /// Elimina la clip e l'audio collegato. Sulla traccia principale il buco si chiude.
    public mutating func rippleDelete(_ id: Clip.ID) throws {
        let p = try editablePath(id)
        let link = tracks[p.track].isMagnetic ? tracks[p.track].clips[p.clip].linkID : nil
        for t in tracks.indices {
            tracks[t].clips.removeAll { $0.id == id || (link != nil && $0.linkID == link) }
        }
        tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        normalize()
    }

    /// Sposta una clip. Sulla traccia principale riordina; altrove trasla,
    /// passando a una traccia libera se la posizione è occupata.
    public mutating func move(_ id: Clip.ID, to newStart: MediaTime) throws {
        let p = try editablePath(id)
        var clip = tracks[p.track].clips.remove(at: p.clip)
        if tracks[p.track].isMagnetic {
            let center = newStart + clip.duration.scaled(by: 0.5)
            let index = tracks[p.track].clips.filter {
                $0.start + $0.duration.scaled(by: 0.5) < center
            }.count
            tracks[p.track].clips.insert(clip, at: index)
        } else {
            clip.start = max(.zero, newStart)
            let kind = tracks[p.track].kind
            if tracks[p.track].clips.contains(where: { $0.span.overlaps(clip.span) }) {
                place(clip, onKind: kind)
            } else {
                tracks[p.track].clips.append(clip)
            }
            tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        }
        normalize()
    }

    // Audio separato, transizioni, velocità --------------------------------------

    /// Primo passo per i tagli a J e a L: dopo la separazione, video e audio si
    /// rifilano in modo indipendente ma restano collegati negli spostamenti.
    @discardableResult
    public mutating func detachAudio(_ id: Clip.ID) throws -> Clip.ID {
        let p = try editablePath(id)
        var video = tracks[p.track].clips[p.clip]
        guard var m = video.media, !m.audioDetached, media[m.assetID]?.hasAudio == true else {
            throw EditError.noAudio
        }
        let link = video.linkID ?? UUID()
        let audio = Clip(content: .media(m), start: video.start, duration: video.duration,
                         speed: video.speed, volume: video.volume, linkID: link)
        m.audioDetached = true
        video.content = .media(m)
        video.linkID = link
        tracks[p.track].clips[p.clip] = video
        place(audio, onKind: .audio)
        return audio.id
    }

    public mutating func setTransition(_ transition: Transition?, into id: Clip.ID) throws {
        let p = try editablePath(id)
        guard tracks[p.track].isMagnetic, p.clip > 0 else { throw EditError.incompatibleTrack }
        tracks[p.track].clips[p.clip].transitionIn = transition
        normalize()
    }

    /// Cambia la velocità mantenendo lo stesso materiale: la durata si adatta.
    public mutating func setSpeed(_ curve: SpeedCurve, for id: Clip.ID) throws {
        let p = try editablePath(id)
        var clip = tracks[p.track].clips[p.clip]
        guard let source = clip.media?.sourceRange.duration else { throw EditError.incompatibleTrack }
        if clip.speed != curve, var m = clip.media {
            m.smooth = nil          // i fotogrammi generati valgono solo per la velocità di partenza
            clip.content = .media(m)
        }
        clip.speed = curve
        clip.duration = max(source.scaled(by: 1 / curve.average), canvas.frameRate.frameDuration)
        tracks[p.track].clips[p.clip] = clip
        normalize()
    }

    // Invarianti ----------------------------------------------------------------

    mutating func shiftLinked(_ link: UUID, excluding id: Clip.ID, by delta: MediaTime) {
        guard delta != .zero else { return }
        for t in tracks.indices where !tracks[t].isMagnetic {
            for c in tracks[t].clips.indices
            where tracks[t].clips[c].linkID == link && tracks[t].clips[c].id != id {
                var clip = tracks[t].clips[c]
                let target = clip.start + delta
                if target < .zero {
                    // Oltre l'inizio della timeline: si taglia la testa, così resta in sincrono.
                    clip = clip.trimmingStart(by: -target, assetDuration: assetDuration(clip),
                                              minimum: canvas.frameRate.frameDuration)
                    clip.start = .zero
                } else {
                    clip.start = target
                }
                tracks[t].clips[c] = clip
            }
        }
    }

    /// Ripristina le regole della timeline dopo ogni modifica:
    /// 1. la traccia principale è senza buchi, con sovrapposizioni solo nelle transizioni;
    /// 2. l'audio collegato segue il suo video;
    /// 3. sulle altre tracce le clip non si sovrappongono (l'eccedenza cambia traccia).
    mutating func normalize() {
        for t in tracks.indices where tracks[t].isMagnetic {
            var cursor = MediaTime.zero
            for c in tracks[t].clips.indices {
                let old = tracks[t].clips[c].start
                if c == 0 {
                    tracks[t].clips[c].transitionIn = nil
                } else if var transition = tracks[t].clips[c].transitionIn {
                    // Mai oltre metà della clip più corta: due transizioni non si toccano.
                    let limit = min(tracks[t].clips[c - 1].duration, tracks[t].clips[c].duration).scaled(by: 0.5)
                    transition.duration = transition.duration.clamped(.zero, limit)
                    tracks[t].clips[c].transitionIn = transition.duration > .zero ? transition : nil
                    cursor = cursor - transition.duration
                }
                tracks[t].clips[c].start = cursor
                if let link = tracks[t].clips[c].linkID {
                    let id = tracks[t].clips[c].id
                    shiftLinked(link, excluding: id, by: cursor - old)
                }
                cursor = tracks[t].clips[c].span.end
            }
        }
        var displaced: [(Clip, Track.Kind)] = []
        for t in tracks.indices where !tracks[t].isMagnetic {
            var kept: [Clip] = []
            for clip in tracks[t].clips.sorted(by: { $0.start < $1.start }) {
                if let last = kept.last, last.span.overlaps(clip.span) {
                    displaced.append((clip, tracks[t].kind))
                } else {
                    kept.append(clip)
                }
            }
            tracks[t].clips = kept
        }
        for (clip, kind) in displaced { place(clip, onKind: kind) }
    }
}
