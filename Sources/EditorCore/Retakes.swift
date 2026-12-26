import Foundation

/// Una frase detta più volte: si tolgono i tentativi e resta l'ultimo.
public struct Retake: Hashable, Sendable {
    public var removed: Range<Int>
    /// Dove ricomincia la versione buona.
    public var kept: Int
}

extension Script {
    /// Frasi ricominciate da capo. Guarda solo in avanti e a breve distanza: un concetto ripreso
    /// minuti dopo è una scelta, non un errore.
    public static func retakes(in words: [TextContent.Word]) -> [Retake] {
        let clean = words.map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let phrases = self.phrases(in: words)
        var found: [Retake] = []
        var i = 0
        while i < phrases.count {
            let first = phrases[i]
            var match: Int?
            if first.count >= 3 {
                for j in phrases.indices where j > i && j <= i + 4 {
                    guard (words[phrases[j].lowerBound].span.start - words[first.upperBound - 1].span.end).seconds < 20 else { break }
                    if restarts(clean[first], in: clean[phrases[j]]) { match = j; break }
                }
            }
            if let match {
                found.append(.init(removed: first, kept: phrases[match].lowerBound))
                // I mozziconi tra un tentativo e l'altro cadono con il tentativo.
                var k = i + 1
                while k < match, phrases[k].count < 3 {
                    found.append(.init(removed: phrases[k], kept: phrases[match].lowerBound))
                    k += 1
                }
                i = k
            } else {
                found += stumbles(in: first, clean)
                i += 1
            }
        }
        return found
    }

    /// Indici delle parole da togliere.
    public static func words(in retakes: [Retake]) -> Set<Int> { Set(retakes.flatMap { Array($0.removed) }) }

    /// Divide dove chi parla si ferma o finisce una frase.
    static func phrases(in words: [TextContent.Word]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for i in words.indices {
            let isLast = i + 1 == words.count
            let ends = ".!?…".contains(words[i].text.last ?? " ")
            let pause = isLast ? 1 : (words[i + 1].span.start - words[i].span.end).seconds
            if isLast || ends || pause > 0.4 { result.append(start..<(i + 1)); start = i + 1 }
        }
        return result
    }

    /// Vero se `next` ricomincia ciò che `attempt` aveva iniziato.
    private static func restarts(_ attempt: ArraySlice<String>, in next: ArraySlice<String>) -> Bool {
        let a = Array(attempt), b = Array(next.prefix(attempt.count + 3))
        // Chi ricomincia riparte dalle stesse parole.
        guard b.count >= 2, a[0] == b[0] || a[1] == b[1] else { return false }
        // Una versione molto più corta di quella precedente non la sostituisce: si perderebbe contenuto.
        guard Double(next.count) >= Double(a.count) * 0.7 else { return false }
        return Double(common(a, b)) >= Double(a.count) * 0.7
    }

    /// Parole in comune nello stesso ordine.
    private static func common(_ a: [String], _ b: [String]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var corner = 0
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = x == b[j] ? corner + 1 : max(above, row[j])
                corner = above
            }
        }
        return row[b.count]
    }

    /// Ripartenze senza pausa: "oggi vi parlo oggi vi parlo di".
    private static func stumbles(in phrase: Range<Int>, _ clean: [String]) -> [Retake] {
        var result: [Retake] = []
        var i = phrase.lowerBound
        outer: while i < phrase.upperBound {
            for n in stride(from: min(8, (phrase.upperBound - i) / 2), through: 2, by: -1)
            where clean[i..<(i + n)] == clean[(i + n)..<(i + 2 * n)] {
                result.append(.init(removed: i..<(i + n), kept: i + n))
                i += n
                continue outer
            }
            i += 1
        }
        return result
    }
}

// MARK: - Voci sintetiche

/// Come è stata creata una voce: permette di rifarla con un'altra voce senza lasciare doppioni.
public struct Speech: Hashable, Codable, Sendable {
    public var textID: Clip.ID
    public var voice: String?
    public var rate: Double
    public var pitch: Double
    public init(textID: Clip.ID, voice: String?, rate: Double, pitch: Double) {
        self.textID = textID; self.voice = voice; self.rate = rate; self.pitch = pitch
    }
}

extension Project {
    public enum SpokenTexts: Hashable, Sendable { case titles, subtitles }

    /// Testi da leggere, in ordine di apparizione.
    public func texts(_ kind: SpokenTexts) -> [Clip] {
        tracks.flatMap(\.clips).filter { clip in
            guard case .text(let text) = clip.content, text.pitch == nil else { return false }
            return (text.isSubtitle == true) == (kind == .subtitles)
                && text.string.contains { $0.isLetter || $0.isNumber }
        }.sorted { $0.start < $1.start }
    }

    /// Mette la voce sotto il suo testo e toglie quella creata prima per lo stesso testo.
    public mutating func setSpeech(_ asset: MediaAsset) throws {
        guard let id = asset.speech?.textID, let p = path(of: id), let text = clip(id) else { throw EditError.clipNotFound }
        // Il testo resta a schermo finché viene letto, ma senza coprire quello dopo.
        let clips = tracks[p.track].clips
        var limit = MediaTime(ticks: .max / 4)
        if p.clip + 1 < clips.count { limit = clips[p.clip + 1].start - text.start }
        let length = max(text.duration, min(asset.duration, limit))
        if length != text.duration { try update(id) { $0.duration = length } }

        let old = Set(media.values.filter { $0.speech?.textID == id }.map(\.id))
        for t in tracks.indices where tracks[t].kind == .audio {
            tracks[t].clips.removeAll { $0.media.map { old.contains($0.assetID) } ?? false }
        }
        tracks.removeAll { $0.kind == .audio && $0.clips.isEmpty }
        media[asset.id] = asset
        place(Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: asset.duration))),
                   start: text.start, duration: asset.duration), onKind: .audio)
    }
}
