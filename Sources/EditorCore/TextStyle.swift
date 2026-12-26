import Foundation

public struct RGBA: Hashable, Codable, Sendable {
    public var r, g, b, a: Double
    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let clear = RGBA(0, 0, 0, 0)
}

public struct TextStyle: Hashable, Codable, Sendable {
    public enum Alignment: String, Codable, Sendable, CaseIterable { case left, center, right }
    public enum Weight: String, Codable, Sendable, CaseIterable { case regular, semibold, black }
    public enum Design: String, Codable, Sendable, CaseIterable { case standard, rounded, serif, mono }
    public enum Animation: String, Codable, Sendable, CaseIterable { 
        case none, fade, pop, slideUp, typewriter
        case slideDown, slideLeft, slideRight, zoom, drop, spin, shake, pulse, flicker
        case words, letters, wave, decode, cursor
    }

    /// Corpo in frazione della larghezza del canvas: cambiando risoluzione il testo non cambia aspetto.
    public var size = 0.08
    public var weight = Weight.black
    public var design = Design.standard
    public var alignment = Alignment.center
    public var color = RGBA.white
    public var strokeColor = RGBA.black
    public var strokeWidth = 0.0            // frazione del corpo
    public var background = RGBA.clear
    public var hasShadow = true
    public var animation = Animation.none
    /// Colore della parola pronunciata; `clear` = nessuna evidenziazione.
    public var highlight = RGBA.clear

    /// Karaoke: restano accese tutte le parole già cantate, non solo quella corrente.
    public var fillsWords: Bool?
    /// Secondo colore: il testo sfuma dall'alto in basso.
    public var gradient: RGBA?
    /// Alone luminoso, 0...1.
    public var glow: Double?
    /// Spessore in rilievo, in frazione del corpo.
    public var depth: Double?
    /// Solo il contorno, senza riempimento.
    public var isHollow: Bool?
    /// Fascia di evidenziatore dietro le parole.
    public var marker: RGBA?
    /// Spazio tra le lettere, in frazione del corpo.
    public var spacing: Double?
    /// Nome PostScript di un carattere; nil = quello di sistema scelto con `design` e `weight`.
    public var font: String?

    public init() {}

    public static let presets: [(name: String, style: TextStyle)] = {
        var bold = TextStyle(); bold.animation = .pop; bold.strokeWidth = 0.08; bold.highlight = RGBA(1, 0.85, 0.1)
        var box = TextStyle(); box.background = RGBA(0, 0, 0, 0.7); box.weight = .semibold; box.size = 0.06; box.hasShadow = false
        var title = TextStyle(); title.design = .serif; title.weight = .regular; title.size = 0.11; title.animation = .fade
        var type = TextStyle(); type.design = .mono; type.weight = .semibold; type.size = 0.06; type.animation = .typewriter
        var neon = TextStyle(); neon.design = .rounded; neon.weight = .semibold; neon.color = RGBA(1, 0.85, 0.98); neon.glow = 1; neon.animation = .flicker
        neon.strokeColor = RGBA(1, 0.2, 0.75); neon.hasShadow = false
        var gold = TextStyle(); gold.design = .serif; gold.color = RGBA(1, 0.93, 0.6); gold.gradient = RGBA(0.78, 0.5, 0.12); gold.size = 0.11; gold.animation = .zoom
        var comic = TextStyle(); comic.color = RGBA(1, 0.85, 0.1); comic.strokeWidth = 0.12; comic.depth = 0.12; comic.size = 0.11; comic.animation = .drop
        var hollow = TextStyle(); hollow.isHollow = true; hollow.strokeColor = .white; hollow.strokeWidth = 0.05; hollow.size = 0.12; hollow.hasShadow = false; hollow.spacing = 0.05
        var marker = TextStyle(); marker.color = .black; marker.marker = RGBA(1, 0.9, 0.2); marker.weight = .semibold; marker.size = 0.065; marker.hasShadow = false; marker.animation = .words
        var cinema = TextStyle(); cinema.weight = .regular; cinema.spacing = 0.35; cinema.size = 0.055; cinema.animation = .fade
        var block = TextStyle(); block.color = RGBA(0.95, 0.3, 0.3); block.gradient = RGBA(0.6, 0.35, 0.95); block.depth = 0.18; block.size = 0.12; block.animation = .letters
        var code = TextStyle(); code.design = .mono; code.color = RGBA(0.3, 1, 0.45); code.glow = 0.5; code.strokeColor = RGBA(0.1, 0.7, 0.25); code.size = 0.06; code.hasShadow = false; code.animation = .decode
        var party = TextStyle(); party.design = .rounded; party.color = RGBA(0.2, 0.8, 0.95); party.strokeColor = .white; party.strokeWidth = 0.14; party.animation = .wave
        var chat = TextStyle(); chat.design = .rounded; chat.weight = .regular; chat.background = RGBA(0.2, 0.5, 1, 0.95); chat.size = 0.05; chat.hasShadow = false; chat.animation = .cursor
        return [("Semplice", TextStyle()), ("Social", bold), ("Riquadro", box), ("Titolo", title), ("Macchina", type),
                ("Neon", neon), ("Oro", gold), ("Fumetto", comic), ("Vuoto", hollow), ("Evidenziatore", marker), ("Cinema", cinema),
                ("Blocchi", block), ("Codice", code), ("Festa", party), ("Messaggio", chat)]
    }()
}

/// Cosa disegnare di un testo a un certo istante.
public struct TextFrame: Hashable, Sendable {
    public var string: String
    public var visibleCharacters: Int       // per l'effetto macchina da scrivere
    public var highlightedWord: Int?
    public var style: TextStyle
    /// Lettere già arrivate, con la parte decimale per quella in arrivo. nil: tutte ferme.
    public var letterProgress: Double?
    /// Fase dell'onda, 0..<1.
    public var wave: Double?
    public var showsCursor = false
    /// Scarto dalla nota in centesimi di semitono, per la barra dell'intonazione.
    public var cents: Double?
    /// Ultimi secondi cantati, in semitoni rispetto alla nota corrente. NaN non è confrontabile: il silenzio è `silence`.
    public var curve: [Float]?
    public static let silence: Float = -999

    public init(string: String, visibleCharacters: Int, highlightedWord: Int?, style: TextStyle) {
        self.string = string
        self.visibleCharacters = visibleCharacters
        self.highlightedWord = highlightedWord
        self.style = style
    }
}

extension Clip {
    /// Caratteri da mostrare perché si leggano le prime `count` parole.
    static func characters(ofWords count: Int, in text: String) -> Int {
        var words = 0, inside = false
        for (i, c) in text.enumerated() {
            if c.isWhitespace {
                if inside, words == count { return i }
                inside = false
            } else if !inside {
                inside = true
                words += 1
            }
        }
        return text.count
    }

    /// Lettere non ancora risolte sostituite da simboli che cambiano; spazi e punteggiatura restano.
    static func scrambled(_ text: String, solved: Int, tick: Int) -> String {
        let symbols = Array("ABCDEFGHKLMNPRSTUVXYZ0123456789#%&")
        return String(text.enumerated().map { i, c in
            guard i >= solved, c.isLetter || c.isNumber else { return c }
            return symbols[abs(i &* 31 &+ tick &* 17 &+ i &* tick) % symbols.count]
        })
    }

    /// Aspetto del testo e animazione di ingresso/uscita all'istante `time` della timeline.
    public func textState(at time: MediaTime) -> (frame: TextFrame, motion: LayerMotion)? {
        guard case .text(let text) = content else { return nil }
        let style = text.style ?? TextStyle()
        let t = (time - start).seconds, total = duration.seconds
        var frame = TextFrame(string: text.string, visibleCharacters: text.string.count, highlightedWord: nil, style: style)
        if let overlay = text.pitch {
            // Senza voce non c'è nulla da mostrare, salvo la traccia che sta ancora scorrendo.
            let pitch = overlay.pitch(at: t), reading = pitch.map(PitchOverlay.reading)
            frame.string = reading.map { overlay.name(of: $0.note) } ?? " "
            frame.visibleCharacters = frame.string.count
            if overlay.showsGauge { frame.cents = reading.map { ($0.cents / 2).rounded() * 2 } }
            if overlay.showsCurve {
                let recent = stride(from: -3.0, through: 0, by: 0.05).map { overlay.pitch(at: t + $0) }
                let center = pitch ?? recent.compactMap { $0 }.last
                if let center { frame.curve = recent.map { $0.map { Float($0 - center.rounded()) } ?? TextFrame.silence } }
            }
            guard reading != nil || frame.curve != nil else { return nil }
        }
        if style.highlight.a > 0 {
            frame.highlightedWord = text.words.lastIndex { $0.span.start.seconds <= t }
        }
        var motion = LayerMotion()
        let length = min(0.3, total / 3)
        let entering = length > 0 ? min(max(t / length, 0), 1) : 1
        let leaving = length > 0 ? min(max((total - t) / length, 0), 1) : 1
        switch style.animation {
        case .none: break
        case .fade:
            motion.opacity = min(entering, leaving)
        case .pop:
            // Supera la misura finale e rientra.
            let x = entering - 1
            motion.scale = 0.6 + 0.4 * (1 + 2.7 * x * x * x + 1.7 * x * x)
            motion.opacity = min(1, entering * 2) * leaving
        case .slideUp:
            let x = 1 - entering
            motion.offset.y = 0.06 * x * x * x
            motion.opacity = min(entering, leaving)
        case .typewriter:
            let typing = min(total * 0.6, Double(text.string.count) * 0.05)
            let progress = typing > 0 ? min(max(t / typing, 0), 1) : 1
            frame.visibleCharacters = Int((Double(text.string.count) * progress).rounded(.up))
        case .slideDown:
            motion.offset.y = -0.06 * pow(1 - entering, 3)
            motion.opacity = min(entering, leaving)
        case .slideLeft, .slideRight:
            // Entra da un lato ed esce dall'altro.
            let side = style.animation == .slideLeft ? 1.0 : -1.0
            motion.offset.x = side * (0.5 * pow(1 - entering, 3) - 0.5 * pow(1 - leaving, 3))
            motion.opacity = min(entering * 2, leaving * 2, 1)
        case .zoom:
            motion.scale = (1 + 0.8 * pow(1 - entering, 3)) * (1 + 0.04 * min(t, 6))
            motion.opacity = min(entering, leaving)
        case .drop:
            // Cade e rimbalza due volte.
            let x = min(max(t / max(min(0.7, total / 2), 0.01), 0), 1)
            func arc(_ center: Double, _ half: Double, _ top: Double) -> Double {
                let d = (x - center) / half
                return top * (1 - d * d)
            }
            let height = x < 0.36 ? arc(0, 0.36, 1) : x < 0.73 ? arc(0.545, 0.185, 0.25) : arc(0.865, 0.135, 0.06)
            motion.offset.y = -0.35 * max(0, height)
            motion.opacity = min(1, x * 8) * leaving
        case .spin:
            motion.rotation = -.pi * pow(1 - entering, 3)
            motion.scale = 0.3 + 0.7 * entering
            motion.opacity = min(entering, leaving)
        case .shake:
            let tick = Double(Int(t * 20))
            motion.offset = Vec2(sin(tick * 12.9) * 0.006, sin(tick * 78.2) * 0.004)
            motion.rotation = sin(tick * 37.7) * 0.02
            motion.opacity = min(entering, leaving)
        case .pulse:
            motion.scale = 1 + 0.06 * sin(t * 2 * .pi * 1.2)
            motion.opacity = min(entering, leaving)
        case .flicker:
            // Accensione incerta di un tubo al neon, poi luce stabile con rari cali.
            let tick = Double(Int(t * 16)), noise = abs(sin(tick * 91.7) * 43758.5).truncatingRemainder(dividingBy: 1)
            motion.opacity = (t < 0.7 ? (noise > 0.45 ? 1 : 0.15) : (noise > 0.985 ? 0.6 : 1)) * leaving
        case .words:
            let words = max(1, text.string.split(whereSeparator: \.isWhitespace).count)
            let shown = min(words, Int(t / min(0.28, total * 0.6 / Double(words))) + 1)
            frame.visibleCharacters = Self.characters(ofWords: shown, in: text.string)
        case .letters:
            let count = Double(text.string.count), typing = min(total * 0.6, count * 0.06)
            let progress = typing > 0 ? t / typing * count : count
            // Oltre l'ultima lettera il testo è fermo: niente ridisegni inutili.
            if progress < count + 4 { frame.letterProgress = (progress * 8).rounded() / 8 }
            motion.opacity = leaving
        case .wave:
            frame.wave = ((t * 0.9).truncatingRemainder(dividingBy: 1) * 30).rounded() / 30
            motion.opacity = min(entering, leaving)
        case .decode:
            let typing = min(total * 0.6, max(0.6, Double(text.string.count) * 0.06))
            let solved = Int(Double(text.string.count) * min(1, t / typing))
            frame.string = Self.scrambled(text.string, solved: solved, tick: Int(t * 18))
        case .cursor:
            let typing = min(total * 0.6, Double(text.string.count) * 0.06)
            let progress = typing > 0 ? min(max(t / typing, 0), 1) : 1
            frame.visibleCharacters = Int((Double(text.string.count) * progress).rounded(.up))
            frame.showsCursor = progress < 1 || Int(t * 2) % 2 == 0
        }
        return (frame, motion)
    }
}

// MARK: - Sottotitoli

public enum SubtitleBuilder {
    /// Raggruppa le parole in righe brevi: si va a capo per lunghezza, per pausa o a fine frase.
    public static func clips(from words: [TextContent.Word], style: TextStyle,
                             maxCharacters: Int = 26, maxWords: Int = 5, gap: Double = 0.6) -> [Clip] {
        var groups: [[TextContent.Word]] = []
        for word in words.sorted(by: { $0.span.start < $1.span.start }) {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var clean = word
            clean.text = text
            if let last = groups.last, let previous = last.last {
                let length = last.reduce(0) { $0 + $1.text.count + 1 } + text.count
                let pause = (word.span.start - previous.span.end).seconds
                let ended = previous.text.last.map { ".!?…".contains($0) } ?? false
                if last.count < maxWords, length <= maxCharacters, pause < gap, !ended {
                    groups[groups.count - 1].append(clean)
                    continue
                }
            }
            groups.append([clean])
        }
        return groups.enumerated().map { i, group in
            let start = group[0].span.start
            // Resta a schermo fino alla riga dopo, se è vicina: niente sfarfallio.
            var end = group[group.count - 1].span.end + MediaTime(seconds: 0.25)
            if i + 1 < groups.count { end = min(end, groups[i + 1][0].span.start) }
            end = max(end, start + MediaTime(seconds: 0.1))
            if i + 1 < groups.count { end = min(end, max(groups[i + 1][0].span.start, start + .init(ticks: 1))) }
            let local = group.map { w -> TextContent.Word in
                .init(text: w.text, span: .init(start: w.span.start - start, duration: w.span.duration))
            }
            var clip = Clip(content: .text(.init(string: group.map(\.text).joined(separator: " "),
                                                 words: local, style: style, isSubtitle: true)),
                            start: start, duration: end - start)
            clip.transform.position = .init(Vec2(0, 0.28))
            return clip
        }
    }
}

extension Project {
    /// Sostituisce i sottotitoli automatici e lascia intatti i testi scritti a mano.
    public mutating func replaceSubtitles(with clips: [Clip]) {
        for t in tracks.indices where tracks[t].kind == .text {
            tracks[t].clips.removeAll { clip in
                if case .text(let text) = clip.content { return text.isSubtitle == true }
                return false
            }
        }
        tracks.removeAll { $0.clips.isEmpty && $0.kind != .main }
        for clip in clips { place(clip, onKind: .text) }
    }

    /// Applica uno stile a tutti i sottotitoli insieme.
    public mutating func restyleSubtitles(_ style: TextStyle) {
        for t in tracks.indices where tracks[t].kind == .text {
            for c in tracks[t].clips.indices {
                guard case .text(var text) = tracks[t].clips[c].content, text.isSubtitle == true else { continue }
                text.style = style
                tracks[t].clips[c].content = .text(text)
            }
        }
    }
}
