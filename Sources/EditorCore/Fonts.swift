import Foundation

public struct FontInfo: Hashable, Sendable, Identifiable {
    /// Nome PostScript: è quello che il sistema usa per ritrovare il carattere.
    public var id: String
    public var title: String
    public init(_ id: String, _ title: String) { self.id = id; self.title = title }

    /// Caratteri inclusi nell'app, con licenza aperta: funzionano su ogni iPhone e anche senza rete.
    public static let included: [(group: String, fonts: [FontInfo])] = [
        ("Titoli", [.init("BebasNeue-Regular", "Bebas Neue"), .init("Anton-Regular", "Anton"), .init("Oswald-Bold", "Oswald"),
                    .init("ArchivoBlack-Regular", "Archivo Black"), .init("Montserrat-ExtraBold", "Montserrat"), .init("Poppins-ExtraBold", "Poppins"),
                    .init("Righteous-Regular", "Righteous")]),
        ("Eleganti", [.init("PlayfairDisplay-Bold", "Playfair"), .init("DMSerifDisplay-Regular", "DM Serif"), .init("AbrilFatface-Regular", "Abril"),
                      .init("Cinzel-Bold", "Cinzel")]),
        ("A mano", [.init("Pacifico-Regular", "Pacifico"), .init("Caveat-Bold", "Caveat"), .init("Lobster-Regular", "Lobster"),
                    .init("DancingScript-Bold", "Dancing"), .init("Satisfy-Regular", "Satisfy"), .init("PermanentMarker-Regular", "Pennarello"),
                    .init("ShadowsIntoLight", "Quaderno")]),
        ("Fantasia", [.init("Bangers-Regular", "Bangers"), .init("LuckiestGuy-Regular", "Luckiest Guy"), .init("Monoton-Regular", "Monoton"),
                      .init("Creepster-Regular", "Creepster"), .init("Orbitron-ExtraBold", "Orbitron"), .init("PressStart2P-Regular", "Press Start"),
                      .init("VT323-Regular", "Terminale"), .init("SpecialElite-Regular", "Special Elite")]),
    ]
}

/// Una parola in bianco e nero, ritagliata a filo d'inchiostro e portata a misura fissa.
/// Serve a confrontare la scritta di una foto con la stessa scritta nei caratteri disponibili.
public struct WordShape: Hashable, Sendable {
    static let width = 128, height = 32
    /// Quantità di inchiostro in ogni cella, 0...1.
    public let cells: [Float]
    /// Larghezza diviso altezza dell'inchiostro.
    public let aspect: Double

    /// `gray`: luminosità 0...255, per righe. Il fondo può essere chiaro o scuro. nil se non c'è una scritta leggibile.
    public init?(gray: [UInt8], columns: Int, rows: Int) {
        guard columns > 7, rows > 7, gray.count >= columns * rows else { return nil }
        let limit = Self.threshold(gray[0..<(columns * rows)])
        // Il fondo è ciò che prevale lungo il bordo.
        var border = 0, bright = 0
        for x in 0..<columns { for y in [0, rows - 1] { border += 1; if gray[y * columns + x] > limit { bright += 1 } } }
        for y in 0..<rows { for x in [0, columns - 1] { border += 1; if gray[y * columns + x] > limit { bright += 1 } } }
        let inkIsDark = bright * 2 > border
        func isInk(_ x: Int, _ y: Int) -> Bool { (gray[y * columns + x] > limit) != inkIsDark }

        var inRow = [Int](repeating: 0, count: rows), inColumn = [Int](repeating: 0, count: columns)
        for y in 0..<rows { for x in 0..<columns where isInk(x, y) { inRow[y] += 1; inColumn[x] += 1 } }
        // Un puntino isolato non deve allargare il ritaglio.
        let smallRow = max(1, columns / 200), smallColumn = max(1, rows / 40)
        guard let top = inRow.firstIndex(where: { $0 >= smallRow }), let bottom = inRow.lastIndex(where: { $0 >= smallRow }),
              let left = inColumn.firstIndex(where: { $0 >= smallColumn }), let right = inColumn.lastIndex(where: { $0 >= smallColumn }),
              bottom - top > 5, right - left > 5 else { return nil }
        let w = Double(right - left + 1), h = Double(bottom - top + 1)
        aspect = w / h
        var cells = [Float](repeating: 0, count: Self.width * Self.height)
        let steps = 3
        for j in 0..<Self.height {
            for i in 0..<Self.width {
                var ink = 0
                for b in 0..<steps {
                    for a in 0..<steps {
                        let fx: Double = (Double(i) + (Double(a) + 0.5) / Double(steps)) / Double(Self.width)
                        let fy: Double = (Double(j) + (Double(b) + 0.5) / Double(steps)) / Double(Self.height)
                        if isInk(left + min(Int(fx * w), Int(w) - 1), top + min(Int(fy * h), Int(h) - 1)) { ink += 1 }
                    }
                }
                cells[j * Self.width + i] = Float(ink) / Float(steps * steps)
            }
        }
        self.cells = cells
    }

    /// Soglia di Otsu: separa al meglio inchiostro e fondo.
    static func threshold(_ gray: ArraySlice<UInt8>) -> UInt8 {
        var histogram = [Double](repeating: 0, count: 256)
        for v in gray { histogram[Int(v)] += 1 }
        let total = Double(gray.count), sum = histogram.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element }
        var below = 0.0, sumBelow = 0.0, best = 0.0, first = 127, last = 127
        for t in 0..<255 {
            below += histogram[t]
            sumBelow += Double(t) * histogram[t]
            let above = total - below
            guard below > 0, above > 0 else { continue }
            let gap: Double = sumBelow / below - (sum - sumBelow) / above
            let score: Double = below * above * gap * gap
            if score > best * (1 + 1e-9) { best = score; first = t; last = t } else if score >= best * (1 - 1e-9) { last = t }
        }
        return UInt8((first + last) / 2)
    }

    /// Somiglianza 0...1. Conta la forma, tollerando un piccolo spostamento, e quanto è larga la scritta.
    public func similarity(to other: WordShape) -> Double {
        var best = 0.0
        for dx in -2...2 {
            var both: Float = 0, any: Float = 0
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let a = cells[y * Self.width + x], k = x + dx
                    let b = k >= 0 && k < Self.width ? other.cells[y * Self.width + k] : 0
                    both += min(a, b)
                    any += max(a, b)
                }
            }
            if any > 0 { best = max(best, Double(both / any)) }
        }
        let stretch = abs(log(aspect / other.aspect))
        return best * exp(-stretch * 1.5)
    }
}
