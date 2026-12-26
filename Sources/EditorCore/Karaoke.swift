import Foundation

/// Una riga cantata, con i tempi del file musicale.
public struct LyricLine: Hashable, Codable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double?
    /// Inizio di ogni parola, se conosciuto.
    public var wordStarts: [Double]?
    public init(text: String, start: Double, end: Double? = nil, wordStarts: [Double]? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.wordStarts = wordStarts
    }
}

public enum Karaoke {
    /// Righe utili di un testo incollato: senza spazi inutili, righe vuote e indicazioni tra parentesi quadre.
    public static func lines(of text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty && !($0.hasPrefix("[") && $0.hasSuffix("]")) }
    }

    /// Legge un file .lrc, anche con i tempi parola per parola: `[00:12.30] <00:12.30> Prima <00:12.80> seconda`.
    public static func parse(lrc: String) -> [LyricLine] {
        var offset = 0.0
        var result: [LyricLine] = []
        for raw in lrc.components(separatedBy: .newlines) {
            var rest = Substring(raw.trimmingCharacters(in: .whitespaces))
            var starts: [Double] = []
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let t = seconds(tag) { starts.append(t) }
                else if tag.lowercased().hasPrefix("offset:") {
                    // Per convenzione un valore positivo anticipa il testo.
                    offset = -(Double(tag.dropFirst(7).trimmingCharacters(in: .whitespaces)) ?? 0) / 1000
                }
                rest = rest[rest.index(after: close)...]
            }
            guard !starts.isEmpty else { continue }
            var words: [(String, Double?)] = [], pending: Double?, last: Double?
            for piece in rest.replacingOccurrences(of: "<", with: " <").replacingOccurrences(of: ">", with: "> ").split(separator: " ") {
                if piece.first == "<", piece.last == ">", let t = seconds(piece.dropFirst().dropLast()) {
                    pending = t
                    last = t
                } else {
                    words.append((String(piece), pending))
                    pending = nil
                }
            }
            // Un tempo dopo l'ultima parola indica la fine della riga.
            let end = pending != nil ? last : nil
            let known = words.compactMap(\.1)
            for start in starts {
                let exact = known.count == words.count && !words.isEmpty && starts.count == 1
                result.append(.init(text: words.map(\.0).joined(separator: " "), start: start, end: end,
                                    wordStarts: exact ? known : nil))
            }
        }
        return result.map { line in
            var line = line
            line.start = max(0, line.start + offset)
            line.end = line.end.map { $0 + offset }
            line.wordStarts = line.wordStarts?.map { max(0, $0 + offset) }
            return line
        }.sorted { $0.start < $1.start }
    }

    private static func seconds(_ text: some StringProtocol) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    /// Righe pronte per lo schermo: quella da cantare, che si colora parola per parola, e sotto la successiva.
    public static func clips(for lines: [LyricLine], music: Clip, style: TextStyle, showsNext: Bool = true) -> [Clip] {
        guard let range = music.media?.sourceRange else { return [] }
        // Una riga vuota nel file segna la fine di quella prima: non si disegna, ma chiude i tempi.
        var result: [Clip] = []
        var previousEnd = music.start
        for (i, line) in lines.enumerated() where !line.text.isEmpty {
            let words = line.text.split(separator: " ").map(String.init)
            let letters = Double(line.text.count)
            let following = i + 1 < lines.count ? lines[i + 1].start : .infinity
            let end = min(line.end ?? line.start + max(1.2, letters * 0.13), following)
            guard end > line.start + 0.05 else { continue }
            let source = TimeSpan(from: .init(seconds: line.start), to: .init(seconds: end))
            guard source.end <= range.end, source.start >= range.start, let sung = music.timelineSpan(ofSource: source) else { continue }

            func place(_ t: Double) -> MediaTime {
                music.timelineSpan(ofSource: .init(start: .init(seconds: t), duration: .init(ticks: 1)))?.start ?? sung.start
            }
            // La riga appare prima di cantarla: serve il tempo di leggerla.
            let start = max(previousEnd, sung.start - .init(seconds: 1.2))
            var starts = line.wordStarts ?? []
            if starts.count != words.count {
                // Senza tempi esatti le parole si dividono la riga in proporzione alla lunghezza.
                let total = words.reduce(0.0) { $0 + Double($1.count) + 1 }
                var used = 0.0
                starts = words.map { word in
                    defer { used += Double(word.count) + 1 }
                    return line.start + (end - line.start) * 0.95 * used / total
                }
            }
            var spans: [TextContent.Word] = []
            for (j, word) in words.enumerated() {
                let from = place(starts[j]) - start, to = (j + 1 < words.count ? place(starts[j + 1]) : sung.end) - start
                spans.append(.init(text: word, span: .init(from: from, to: max(from, to))))
            }
            var text = line.text
            if showsNext, let next = lines[(i + 1)...].first(where: { !$0.text.isEmpty }), next.start - end < 6 { text += "\n" + next.text }
            var clip = Clip(content: .text(.init(string: text, words: spans, style: style, isSubtitle: true)),
                            start: start, duration: sung.end - start)
            clip.transform.position = .init(Vec2(0, 0.22))
            result.append(clip)
            previousEnd = sung.end
        }
        return result
    }

    public static let style: TextStyle = {
        var style = TextStyle()
        style.size = 0.062
        style.design = .rounded
        style.strokeWidth = 0.1
        style.highlight = RGBA(1, 0.8, 0.1)
        style.fillsWords = true
        return style
    }()
}
