import Foundation

// MARK: - Montaggio dal testo

public enum Script {
    /// Esitazioni, intercalari isolati e parole ripetute per errore.
    public static func hesitations(in words: [TextContent.Word]) -> Set<Int> {
        func clean(_ i: Int) -> String { words[i].text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let sounds: Set<String> = ["eh", "ehm", "ehmm", "emm", "mmm", "mm", "uh", "uhm", "um", "umm", "hmm", "ah", "er", "erm"]
        // Queste parole hanno anche un senso pieno: si tolgono solo se isolate tra due pause o virgole.
        let fillers: Set<String> = ["cioè", "praticamente", "insomma", "diciamo", "tipo", "allora", "ecco", "like", "basically", "literally"]
        // Raddoppi voluti, da non toccare.
        let emphatic: Set<String> = ["molto", "tanto", "piano", "sì", "no", "poi", "via", "bene", "very", "really", "so"]
        var found: Set<Int> = []
        for i in words.indices {
            let word = clean(i)
            if word.isEmpty { continue }
            if sounds.contains(word) { found.insert(i); continue }
            let pauseBefore = i == 0 || (words[i].span.start - words[i - 1].span.end).seconds > 0.18 || ",.;:".contains(words[i - 1].text.last ?? " ")
            let pauseAfter = i + 1 == words.count || (words[i + 1].span.start - words[i].span.end).seconds > 0.18 || ",.;:".contains(words[i].text.last ?? " ")
            if fillers.contains(word), pauseBefore, pauseAfter { found.insert(i); continue }
            // "il il video": si toglie la prima, che di solito è quella detta male.
            if i + 1 < words.count, clean(i + 1) == word, !emphatic.contains(word), word.count < 9,
               !".!?".contains(words[i].text.last ?? " "), (words[i + 1].span.start - words[i].span.end).seconds < 0.8 { found.insert(i) }
        }
        return found
    }

    /// Tratti da togliere per cancellare queste parole, compresa la pausa che resterebbe doppia.
    public static func spans(removing chosen: Set<Int>, from words: [TextContent.Word]) -> [TimeSpan] {
        var result: [TimeSpan] = []
        var i = 0
        while i < words.count {
            guard chosen.contains(i) else { i += 1; continue }
            var last = i
            while chosen.contains(last + 1) { last += 1 }
            let before = i > 0 ? words[i - 1].span.end : max(.zero, words[i].span.start - .init(seconds: 0.1))
            let after = last + 1 < words.count ? words[last + 1].span.start : words[last].span.end + .init(seconds: 0.1)
            // Un piccolo respiro prima e dopo: i tagli a filo di parola mangiano le consonanti.
            let head = min(MediaTime(seconds: 0.06), max(.zero, words[i].span.start - before).scaled(by: 0.5))
            let tail = min(MediaTime(seconds: 0.06), max(.zero, after - words[last].span.end).scaled(by: 0.5))
            let span = TimeSpan(from: before + head, to: max(after - tail, words[last].span.end))
            if span.duration > .zero { result.append(span) }
            i = last + 1
        }
        return result
    }

    /// Le parole rimaste, con i nuovi tempi, dopo aver tolto quei tratti.
    public static func words(_ words: [TextContent.Word], after chosen: Set<Int>, removing spans: [TimeSpan]) -> [TextContent.Word] {
        words.enumerated().filter { !chosen.contains($0.offset) }.map { _, word in
            var word = word
            let shift = spans.filter { $0.end <= word.span.start + .init(seconds: 0.001) }.reduce(MediaTime.zero) { $0 + $1.duration }
            word.span.start = word.span.start - shift
            return word
        }
    }
}

// MARK: - File di sottotitoli

public enum SubRip {
    public static func text(of project: Project) -> String {
        let clips = project.tracks.filter { $0.kind == .text }.flatMap(\.clips).sorted { $0.start < $1.start }
        var number = 0
        return clips.compactMap { clip -> String? in
            guard case .text(let text) = clip.content, text.isSubtitle == true, !text.string.isEmpty else { return nil }
            number += 1
            return "\(number)\n\(stamp(clip.start)) --> \(stamp(clip.span.end))\n\(text.string)\n"
        }.joined(separator: "\n")
    }

    private static func stamp(_ time: MediaTime) -> String {
        let ms = Int((time.seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// Legge anche i file con la virgola, il punto, o righe di stile tra parentesi angolari.
    public static func clips(from file: String, style: TextStyle) -> [Clip] {
        let blocks = file.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n\n")
        return blocks.compactMap { block -> Clip? in
            let lines = block.split(separator: "\n").map(String.init)
            guard let k = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let times = lines[k].components(separatedBy: "-->").compactMap(seconds)
            let text = lines[(k + 1)...].joined(separator: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            guard times.count == 2, times[1] > times[0], !text.isEmpty else { return nil }
            var clip = Clip(content: .text(.init(string: text, words: [], style: style, isSubtitle: true)),
                            start: .init(seconds: times[0]), duration: .init(seconds: times[1] - times[0]))
            clip.transform.position = .init(Vec2(0, 0.28))
            return clip
        }
    }

    private static func seconds(_ text: String) -> Double? {
        let clean = text.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let parts = clean.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        return parts.count == 3 || parts.count == 2 ? parts.reduce(0) { $0 * 60 + $1 } : nil
    }
}

// MARK: - Modelli

extension Project {
    /// Clip della traccia principale che un modello chiede di riempire.
    public var templateSlots: [Clip.ID] {
        tracks.first(where: \.isMagnetic)?.clips.filter { $0.media != nil }.map(\.id) ?? []
    }

    /// Sostituisce il contenuto di una clip lasciando intatti durata, effetti, animazioni e transizioni.
    ///
    /// Un video lungo entra dalla parte centrale; uno troppo corto rallenta quanto basta, fino a metà velocità,
    /// così il montaggio resta a tempo con la musica.
    public mutating func replaceMedia(of id: Clip.ID, with asset: MediaAsset) throws {
        guard let p = path(of: id), var clip = clip(id), var m = clip.media else { throw EditError.incompatibleTrack }
        guard !tracks[p.track].isLocked else { throw EditError.trackLocked }
        let wasImage = media[m.assetID]?.kind == .image
        media[asset.id] = asset
        m.assetID = asset.id
        m.smooth = nil
        m.enhanced = nil
        m.steady = nil
        if asset.kind == .image {
            clip.speed = .normal
            m.sourceRange = .init(start: .zero, duration: clip.duration)
        } else {
            if wasImage { clip.speed = .normal }
            var needed = clip.duration.scaled(by: clip.speed.average)
            if needed > asset.duration {
                let factor = max(Double(asset.duration.ticks) / Double(needed.ticks), 0.5)
                clip.speed = SpeedCurve(points: clip.speed.points.map { .init($0.position, $0.speed * factor) })
                needed = clip.duration.scaled(by: clip.speed.average)
                if needed > asset.duration {
                    // Nemmeno a metà velocità basta: la clip si accorcia.
                    clip.duration = asset.duration.scaled(by: 1 / clip.speed.average)
                    needed = asset.duration
                }
            }
            m.sourceRange = .init(start: (asset.duration - needed).scaled(by: 0.5), duration: needed)
        }
        clip.content = .media(m)
        tracks[p.track].clips[p.clip] = clip
        // L'audio separato apparteneva al vecchio video.
        if let link = clip.linkID, tracks.contains(where: { $0.kind == .audio && $0.clips.contains { $0.linkID == link } }) {
            // Gli altri livelli legati (la carta di una foto, i piani di una scena) restano al loro posto.
            for t in tracks.indices where tracks[t].kind == .audio { tracks[t].clips.removeAll { $0.linkID == link && $0.id != id } }
            m.audioDetached = false
            tracks[p.track].clips[p.clip].content = .media(m)
        }
        tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        normalize()
    }

    // MARK: - Oscuramento

    /// Copre un soggetto in movimento con una sfocatura o dei pixel. Il risultato sono una copia della clip e una
    /// maschera con keyframe: si può spostare, allargare o togliere come qualunque livello.
    /// `turn`: porta un punto dell'immagine raddrizzata in quella registrata, dove vive la maschera.
    @discardableResult
    public mutating func cover(_ id: Clip.ID, following samples: [SubjectSample], size: Vec2, pixelated: Bool, turn: Affine) throws -> Clip.ID {
        guard let clip = clip(id), clip.media != nil, let first = samples.first, let last = samples.last, let p = path(of: id) else {
            throw EditError.incompatibleTrack
        }
        var copy = clip
        copy.id = UUID()
        copy.linkID = nil
        copy.transitionIn = nil
        if case .media(var m) = copy.content { m.audioDetached = true; copy.content = .media(m) }
        let steady = Reframe.simplify(Reframe.smooth(samples, radius: 0.12), tolerance: 0.004)
        let points = steady.map { (time: $0.time, point: turn.apply($0.center)) }
        // Una rotazione di 90 gradi scambia larghezza e altezza.
        let isTurned = abs(turn.b) > abs(turn.a)
        copy.editEffect(.mask) { effect in
            func track(_ value: @escaping (Vec2) -> Double) -> Animatable<Double> {
                Animatable(value(points[0].point), keyframes: points.map { .init(time: $0.time, value: value($0.point), easing: .linear) })
            }
            effect.parameters = ["shape": .init(2), "feather": .init(0.12), "x": track { $0.x }, "y": track { $0.y },
                                 "w": .init(isTurned ? size.y : size.x), "h": .init(isTurned ? size.x : size.y)]
        }
        copy.editEffect(pixelated ? .pixelate : .blur) { $0.parameters["amount"] = .init(pixelated ? 0.75 : 0.9) }
        // Solo finché il soggetto si vede.
        if last.time < copy.duration - .init(seconds: 0.1) { copy = try copy.split(atLocal: last.time).0 }
        if first.time > .init(seconds: 0.05) { copy = try copy.split(atLocal: first.time).1 }
        let newID = copy.id
        tracks.insert(Track(kind: .overlay, clips: [copy]), at: p.track + 1)
        return newID
    }
}
