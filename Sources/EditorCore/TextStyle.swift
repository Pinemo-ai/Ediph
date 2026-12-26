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
    public enum Animation: String, Codable, Sendable, CaseIterable { case none, fade, pop, slideUp, typewriter }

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

    public init() {}

    public static let presets: [(name: String, style: TextStyle)] = {
        var bold = TextStyle(); bold.animation = .pop; bold.strokeWidth = 0.08; bold.highlight = RGBA(1, 0.85, 0.1)
        var box = TextStyle(); box.background = RGBA(0, 0, 0, 0.7); box.weight = .semibold; box.size = 0.06; box.hasShadow = false
        var title = TextStyle(); title.design = .serif; title.weight = .regular; title.size = 0.11; title.animation = .fade
        var type = TextStyle(); type.design = .mono; type.weight = .semibold; type.size = 0.06; type.animation = .typewriter
        return [("Semplice", TextStyle()), ("Social", bold), ("Riquadro", box), ("Titolo", title), ("Macchina", type)]
    }()
}

/// Cosa disegnare di un testo a un certo istante.
public struct TextFrame: Hashable, Sendable {
    public var string: String
    public var visibleCharacters: Int       // per l'effetto macchina da scrivere
    public var highlightedWord: Int?
    public var style: TextStyle

    public init(string: String, visibleCharacters: Int, highlightedWord: Int?, style: TextStyle) {
        self.string = string
        self.visibleCharacters = visibleCharacters
        self.highlightedWord = highlightedWord
        self.style = style
    }
}

extension Clip {
    /// Aspetto del testo e animazione di ingresso/uscita all'istante `time` della timeline.
    public func textState(at time: MediaTime) -> (frame: TextFrame, motion: LayerMotion)? {
        guard case .text(let text) = content else { return nil }
        let style = text.style ?? TextStyle()
        let t = (time - start).seconds, total = duration.seconds
        var frame = TextFrame(string: text.string, visibleCharacters: text.string.count, highlightedWord: nil, style: style)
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
