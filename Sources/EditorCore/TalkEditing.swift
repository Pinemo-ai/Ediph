import Foundation

// MARK: - Pause

public enum Silence {
    /// Pause tra i tratti di voce dentro `span`. `padding`: respiro lasciato prima e dopo le parole.
    public static func gaps(in span: TimeSpan, voice: [TimeSpan], minimum: Double, padding: Double = 0.12) -> [TimeSpan] {
        let pad = MediaTime(seconds: padding)
        var cursor = span.start, result: [TimeSpan] = []
        for v in voice.sorted(by: { $0.start < $1.start }) where v.overlaps(span) {
            let end = v.start - pad
            if end > cursor { result.append(.init(from: cursor, to: end)) }
            cursor = max(cursor, v.end + pad)
        }
        if cursor < span.end { result.append(.init(from: cursor, to: span.end)) }
        return result.filter { $0.duration.seconds >= minimum }
    }
}

extension Project {
    /// Toglie un tratto di tempo dal montaggio. Testi, sticker e livelli restano agganciati a ciò che
    /// accompagnavano; la musica, che non è legata a nulla, continua senza salti.
    public mutating func removeTime(_ span: TimeSpan) throws {
        guard let main = tracks.first(where: \.isMagnetic), !main.isLocked else { throw EditError.trackLocked }
        guard span.duration > .zero else { return }
        // Prima i livelli, finché i tempi sono quelli di partenza.
        let links = Set(main.clips.compactMap(\.linkID))
        for t in tracks.indices where !tracks[t].isMagnetic && !tracks[t].isLocked {
            var result: [Clip] = []
            for var clip in tracks[t].clips {
                let isMusic = tracks[t].kind == .audio && clip.linkID == nil
                if isMusic || clip.linkID.map(links.contains) == true || clip.span.end <= span.start {
                    result.append(clip)
                } else if clip.start >= span.end {
                    clip.start = clip.start - span.duration
                    result.append(clip)
                } else if clip.start >= span.start, clip.span.end <= span.end {
                    continue                                    // tutta nel tratto tolto
                } else {
                    let a = max(clip.start, span.start) - clip.start, b = min(clip.span.end, span.end) - clip.start
                    let left = a > .zero ? try clip.split(atLocal: a).0 : nil
                    var right = b < clip.duration ? try clip.split(atLocal: b).1 : nil
                    right?.start = span.start
                    if clip.media == nil, var joined = left, let right {
                        // Un testo a cavallo del taglio resta uno solo, più breve.
                        joined.duration = joined.duration + right.duration
                        if case .text(var text) = joined.content {
                            for i in text.words.indices where text.words[i].span.start >= b { text.words[i].span.start = text.words[i].span.start - (b - a) }
                            joined.content = .text(text)
                        }
                        result.append(joined)
                    } else {
                        if let left { result.append(left) }
                        if let right { result.append(right) }
                    }
                }
            }
            tracks[t].clips = result
        }
        // Poi la traccia principale, con l'audio collegato.
        for clip in main.clips.reversed() where clip.span.overlaps(span) {
            var id = clip.id
            if span.end < clip.span.end { _ = try split(id, at: span.end) }
            if span.start > clip.start { id = try split(id, at: span.start) }
            try rippleDelete(id)
        }
        tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        normalize()
    }

    /// Toglie tutte le pause insieme. Restituisce quanto tempo si è risparmiato.
    @discardableResult
    public mutating func removeSilences(_ gaps: [TimeSpan]) throws -> MediaTime {
        let before = duration
        for gap in gaps.sorted(by: { $0.start > $1.start }) { try removeTime(gap) }
        return before - duration
    }

    // MARK: - Fermo immagine

    /// Inserisce una foto del fotogramma sotto il cursore, con lo stesso aspetto della clip.
    @discardableResult
    public mutating func freeze(_ id: Clip.ID, at time: MediaTime, image: MediaAsset, duration: MediaTime) throws -> Clip.ID {
        guard let clip = clip(id), let p = path(of: id), tracks[p.track].isMagnetic else { throw EditError.incompatibleTrack }
        guard !tracks[p.track].isLocked else { throw EditError.trackLocked }
        guard clip.span.contains(time) else { throw EditError.outsideClip }
        media[image.id] = image
        let local = time - clip.start
        var still = Clip(content: .media(.init(assetID: image.id, sourceRange: .init(start: .zero, duration: duration))), duration: duration)
        // Inquadratura e colore di quell'istante, senza animazione: l'immagine deve sembrare fermarsi.
        still.transform.position = .init(clip.transform.position.value(at: local))
        still.transform.scale = .init(clip.transform.scale.value(at: local))
        still.transform.rotation = .init(clip.transform.rotation.value(at: local))
        still.opacity = .init(clip.opacity.value(at: local))
        still.effects = clip.effects.filter { $0.kind != .removeBackground }.map { effect in
            var copy = effect
            copy.id = UUID()
            copy.parameters = effect.parameters.mapValues { .init($0.value(at: local)) }
            return copy
        }
        // Tutto ciò che viene dopo scorre in avanti, tranne la musica.
        for t in tracks.indices where !tracks[t].isMagnetic && !tracks[t].isLocked {
            for c in tracks[t].clips.indices where tracks[t].clips[c].start >= time && tracks[t].clips[c].linkID == nil && tracks[t].kind != .audio {
                tracks[t].clips[c].start += duration
            }
        }
        if time > clip.start { _ = try split(id, at: time) }
        guard let place = path(of: id) else { throw EditError.clipNotFound }
        tracks[place.track].clips.insert(still, at: time > clip.start ? place.clip + 1 : place.clip)
        normalize()
        return still.id
    }

    // MARK: - Testo dietro la persona

    /// Mette la persona davanti al testo: ricopia il video sopra, con lo sfondo tolto, solo per la durata del testo.
    public mutating func placeBehindPerson(_ textID: Clip.ID) throws {
        guard let text = clip(textID), let p = path(of: textID), text.media == nil else { throw EditError.incompatibleTrack }
        guard let main = tracks.first(where: \.isMagnetic) else { throw EditError.incompatibleTrack }
        var copies: [Clip] = []
        for clip in main.clips where clip.span.overlaps(text.span) && clip.media.flatMap({ media[$0.assetID]?.kind }) == .video {
            var copy = clip
            if text.span.end < copy.span.end { copy = try copy.split(atLocal: text.span.end - copy.start).0 }
            if text.start > copy.start { copy = try copy.split(atLocal: text.start - copy.start).1 }
            copy.id = UUID()
            copy.linkID = nil
            copy.transitionIn = nil
            guard var m = copy.media else { continue }
            m.audioDetached = true              // il suono resta quello della traccia principale
            copy.content = .media(m)
            copy.editEffect(.removeBackground) { _ in }
            copies.append(copy)
        }
        guard !copies.isEmpty else { throw EditError.incompatibleTrack }
        // Due clip in dissolvenza si sovrappongono: servono tracce diverse.
        var index = p.track + 1
        while !copies.isEmpty {
            var row: [Clip] = [], rest: [Clip] = []
            for clip in copies { if row.last.map({ $0.span.overlaps(clip.span) }) == true { rest.append(clip) } else { row.append(clip) } }
            tracks.insert(Track(kind: .overlay, clips: row), at: index)
            index += 1
            copies = rest
        }
    }

    // MARK: - Correzione dei sottotitoli

    /// Corregge una parola in tutti i sottotitoli, conservando i tempi. Restituisce quante volte.
    @discardableResult
    public mutating func correctSubtitles(_ wrong: String, to right: String) -> Int {
        let target = Self.key(wrong)
        guard !target.isEmpty, !target.contains(" ") else { return 0 }
        var count = 0
        for t in tracks.indices where tracks[t].kind == .text {
            for c in tracks[t].clips.indices {
                guard case .text(var text) = tracks[t].clips[c].content, text.isSubtitle == true else { continue }
                var changed = false
                func fix(_ word: String) -> String {
                    guard Self.key(word) == target else { return word }
                    changed = true
                    // La punteggiatura attaccata alla parola resta.
                    let core = word.trimmingCharacters(in: .punctuationCharacters)
                    return word.replacingOccurrences(of: core, with: right)
                }
                for i in text.words.indices { text.words[i].text = fix(text.words[i].text) }
                changed = false
                text.string = text.string.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                    line.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
                        if Self.key(String(word)) == target { count += 1 }
                        return fix(String(word))
                    }.joined(separator: " ")
                }.joined(separator: "\n")
                if changed { tracks[t].clips[c].content = .text(text) }
            }
        }
        return count
    }

    private static func key(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).lowercased()
    }

    // MARK: - Da video lungo a clip brevi

    /// Il tratto `span` come montaggio a sé, che comincia da zero.
    public func excerpt(_ span: TimeSpan, name: String) throws -> Project {
        var result = self
        result.id = UUID()
        result.name = name
        result.playhead = nil
        for t in result.tracks.indices {
            result.tracks[t].isLocked = false
            result.tracks[t].clips = try result.tracks[t].clips.compactMap { clip in
                guard clip.span.overlaps(span) else { return nil }
                var part = clip
                if span.end < part.span.end { part = try part.split(atLocal: span.end - part.start).0 }
                if span.start > part.start { part = try part.split(atLocal: span.start - part.start).1 }
                part.id = clip.id
                part.start = part.start - span.start
                return part
            }
        }
        result.tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        result.normalize()
        return result
    }
}

/// Un momento che può vivere da solo.
public struct Highlight: Hashable, Sendable {
    public var span: TimeSpan
    public var title: String
    public var score: Double
    /// Perché è stato scelto, da mostrare a chi decide.
    public var reasons: [String]
}

public enum HighlightFinder {
    /// Cerca tratti che cominciano e finiscono con una frase intera, ordinati dal più promettente.
    /// Il punteggio si basa su indizi semplici e spiegabili: ritmo del parlato, domande, numeri, parole che aprono un discorso.
    public static func find(in words: [TextContent.Word], levels: AudioLevels? = nil, length: ClosedRange<Double> = 15...60,
                            count: Int = 5) -> [Highlight] {
        // Frasi: finiscono con la punteggiatura o con una pausa.
        var sentences: [(range: Range<Int>, start: Double, end: Double)] = [], first = 0
        for i in words.indices {
            let ends = words[i].text.last.map { ".!?…".contains($0) } ?? false
            let pause = i + 1 < words.count ? (words[i + 1].span.start - words[i].span.end).seconds : .infinity
            if ends || pause > 0.9 {
                sentences.append((first..<i + 1, words[first].span.start.seconds, words[i].span.end.seconds))
                first = i + 1
            }
        }
        var all: [Highlight] = []
        for a in sentences.indices {
            for b in a..<sentences.count {
                let duration = sentences[b].end - sentences[a].start
                if duration > length.upperBound { break }
                guard duration >= length.lowerBound else { continue }
                all.append(rate(words[sentences[a].range.lowerBound..<sentences[b].range.upperBound],
                                opening: words[sentences[a].range], duration: duration, levels: levels, ideal: length))
            }
        }
        var chosen: [Highlight] = []
        for h in all.sorted(by: { $0.score > $1.score }) where !chosen.contains(where: { $0.span.overlaps(h.span) }) {
            chosen.append(h)
            if chosen.count == count { break }
        }
        return chosen
    }

    private static let hooks: Set<String> = [
        "perché", "come", "segreto", "errore", "errori", "attenzione", "mai", "sempre", "nessuno", "importante", "incredibile", "scoperto",
        "consiglio", "trucco", "problema", "verità", "primo", "finalmente", "why", "how", "secret", "mistake", "never", "always", "truth", "best",
    ]
    /// Un tratto che si apre così ha perso per strada il soggetto.
    private static let dangling: Set<String> = ["e", "ma", "però", "quindi", "infatti", "anche", "questo", "quello", "and", "but", "so", "also", "this", "that"]

    private static func rate(_ words: ArraySlice<TextContent.Word>, opening: ArraySlice<TextContent.Word>, duration: Double,
                             levels: AudioLevels?, ideal: ClosedRange<Double>) -> Highlight {
        func clean(_ w: TextContent.Word) -> String { w.text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        var score = 0.0, reasons: [String] = []
        let pace = Double(words.count) / duration
        score += min(pace / 2.8, 1.2)
        if pace > 2.6 { reasons.append("ritmo serrato") }
        if opening.contains(where: { $0.text.contains("?") }) { score += 0.8; reasons.append("si apre con una domanda") }
        else if words.contains(where: { $0.text.contains("?") }) { score += 0.3 }
        if opening.contains(where: { hooks.contains(clean($0)) }) { score += 0.6; reasons.append("inizio che incuriosisce") }
        if let word = opening.first, dangling.contains(clean(word)) { score -= 0.7 }
        if words.contains(where: { $0.text.contains(where: \.isNumber) }) { score += 0.25; reasons.append("cita dati") }
        if let levels, let a = words.first?.span.start.seconds, let b = words.last?.span.end.seconds {
            // Voce più viva della media del video.
            let part = levels.rms[min(Int(a / levels.step), levels.rms.count)..<min(Int(b / levels.step), levels.rms.count)]
            let mean = levels.rms.reduce(0, +) / Float(max(levels.rms.count, 1)), here = part.reduce(0, +) / Float(max(part.count, 1))
            if mean > 0, here > mean * 1.15 { score += 0.4; reasons.append("voce più intensa") }
        }
        // Tra due tratti simili vince quello vicino ai trenta secondi.
        let target = min(max(30, ideal.lowerBound), ideal.upperBound)
        score -= abs(duration - target) / 60
        let title = opening.prefix(7).map(\.text).joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
        let first = words.first!.span.start, last = words.last!.span.end
        return .init(span: .init(from: max(.zero, first - .init(seconds: 0.15)), to: last + .init(seconds: 0.25)), title: title, score: score, reasons: reasons)
    }
}
