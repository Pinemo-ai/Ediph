import Foundation

/// Filtro pronto, descritto da pochi numeri invece che da un file: si può regolare e pesa zero.
public struct Look: Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case film = "Pellicola", cinema = "Cinema", light = "Luminosi", mood = "Atmosfera", mono = "Bianco e nero", bold = "Decisi"
    }
    public var name: String
    public var group: Group
    var contrast = 0.0                  // -1...1, curva a S attorno al grigio medio
    var fade = 0.0                      // neri sollevati, come una stampa vecchia
    var saturation = 1.0
    var warmth = 0.0
    var tint = 0.0                      // positivo: magenta
    var shadows = [0.0, 0, 0]           // colore aggiunto nelle ombre
    var lights = [0.0, 0, 0]            // e nelle luci
    var gamma = 1.0
    /// Quanto risparmiare i toni della pelle dalle dominanti: i volti restano credibili.
    var skin = 0.6
    var isMono = false
    /// Peso dei canali nel bianco e nero.
    var mix = [0.3, 0.59, 0.11]

    init(_ name: String, _ group: Group, _ edit: (inout Look) -> Void) {
        self.name = name
        self.group = group
        edit(&self)
    }

    public static func named(_ name: String) -> Look? { all.first { $0.name == name } }

    public static let all: [Look] = [
        .init("Analogica", .film) { $0.fade = 0.07; $0.contrast = 0.12; $0.saturation = 0.9; $0.warmth = 0.12; $0.shadows = [0, 0.012, 0.02] },
        .init("Istantanea", .film) { $0.fade = 0.12; $0.contrast = -0.05; $0.saturation = 0.85; $0.shadows = [0.01, 0.015, 0.05]; $0.lights = [0.05, 0.03, -0.05] },
        .init("Estate 76", .film) { $0.fade = 0.05; $0.warmth = 0.35; $0.saturation = 1.08; $0.contrast = 0.1; $0.lights = [0.05, 0.015, -0.06] },
        .init("Diapositiva", .film) { $0.contrast = 0.35; $0.saturation = 1.22; $0.shadows = [0, 0, 0.02] },
        .init("Scaduta", .film) { $0.fade = 0.1; $0.tint = 0.18; $0.saturation = 0.8; $0.shadows = [0.03, -0.01, 0.045]; $0.lights = [0.02, 0.03, -0.05] },
        .init("Foglia e fuoco", .cinema) { $0.contrast = 0.22; $0.shadows = [-0.05, 0.02, 0.07]; $0.lights = [0.08, 0.02, -0.07]; $0.saturation = 1.05; $0.skin = 0.8 },
        .init("Notte americana", .cinema) { $0.gamma = 0.78; $0.warmth = -0.4; $0.saturation = 0.7; $0.contrast = 0.15; $0.shadows = [-0.02, 0, 0.05]; $0.skin = 0.2 },
        .init("Thriller", .cinema) { $0.contrast = 0.3; $0.saturation = 0.6; $0.shadows = [-0.02, 0.015, 0.03]; $0.lights = [-0.01, 0.02, 0] },
        .init("Deserto", .cinema) { $0.warmth = 0.45; $0.saturation = 0.82; $0.contrast = 0.2; $0.lights = [0.04, 0.02, -0.06] },
        .init("Metropoli", .cinema) { $0.warmth = -0.18; $0.contrast = 0.25; $0.saturation = 0.85; $0.lights = [0.03, 0.02, 0] },
        .init("Limpido", .light) { $0.gamma = 1.12; $0.contrast = 0.1; $0.saturation = 1.1 },
        .init("Latte", .light) { $0.gamma = 1.25; $0.fade = 0.05; $0.contrast = -0.12; $0.saturation = 0.85 },
        .init("Mattino", .light) { $0.gamma = 1.15; $0.warmth = 0.15; $0.saturation = 0.98; $0.lights = [0.03, 0.02, 0] },
        .init("Mare", .light) { $0.gamma = 1.08; $0.warmth = -0.15; $0.saturation = 1.15; $0.shadows = [-0.02, 0.015, 0.03] },
        .init("Pesca", .light) { $0.gamma = 1.12; $0.warmth = 0.2; $0.tint = 0.08; $0.saturation = 0.95; $0.lights = [0.04, 0, 0] },
        .init("Nebbia", .mood) { $0.fade = 0.14; $0.contrast = -0.2; $0.saturation = 0.6; $0.warmth = -0.08 },
        .init("Autunno", .mood) { $0.warmth = 0.3; $0.saturation = 0.92; $0.contrast = 0.12; $0.shadows = [0.03, 0.01, -0.02] },
        .init("Lilla", .mood) { $0.tint = 0.15; $0.fade = 0.06; $0.saturation = 0.85; $0.shadows = [0.03, -0.005, 0.06]; $0.lights = [0.02, 0, 0.03] },
        .init("Bosco", .mood) { $0.tint = -0.12; $0.saturation = 0.8; $0.contrast = 0.1; $0.shadows = [-0.01, 0.025, 0.005] },
        .init("Grigio perla", .mono) { $0.isMono = true; $0.fade = 0.05; $0.contrast = 0.05 },
        .init("Reportage", .mono) { $0.isMono = true; $0.contrast = 0.5; $0.mix = [0.45, 0.45, 0.1] },
        .init("Ritratto d'epoca", .mono) { $0.isMono = true; $0.fade = 0.06; $0.contrast = 0.1; $0.lights = [0.06, 0.02, -0.06]; $0.shadows = [0.03, 0.01, -0.01]; $0.mix = [0.5, 0.4, 0.1] },
        .init("Selenio", .mono) { $0.isMono = true; $0.contrast = 0.25; $0.shadows = [0.005, 0, 0.045] },
        .init("Pop", .bold) { $0.contrast = 0.3; $0.saturation = 1.45; $0.skin = 0.9 },
        .init("Neon di notte", .bold) { $0.contrast = 0.3; $0.saturation = 1.25; $0.shadows = [0.05, -0.02, 0.1]; $0.lights = [-0.02, 0.03, 0.06]; $0.skin = 0.3 },
        .init("Processo incrociato", .bold) { $0.contrast = 0.35; $0.saturation = 1.15; $0.shadows = [-0.03, 0.01, 0.08]; $0.lights = [0.05, 0.07, -0.1]; $0.skin = 0.3 },
    ]

    public func apply(_ c: [Double]) -> [Double] {
        func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
        var x = c.map { pow(clamp($0), 1 / gamma) }
        let before = 0.2126 * x[0] + 0.7152 * x[1] + 0.0722 * x[2]
        // Quanto è pelle: arancio poco saturo, a qualunque luminosità.
        let (h, s, _) = ColorCube.toHSL(c)
        let distance = min(abs(h - 0.06), 1 - abs(h - 0.06))
        let protect = 1 - skin * max(0, 1 - distance / 0.07) * min(1, s * 4) * (isMono ? 0 : 1)

        x[0] *= 1 + (0.16 * warmth + 0.06 * tint) * protect
        x[1] *= 1 + (0.02 * warmth - 0.12 * tint) * protect
        x[2] *= 1 + (-0.18 * warmth + 0.06 * tint) * protect
        let luma = isMono ? mix[0] * x[0] + mix[1] * x[1] + mix[2] * x[2] : 0.2126 * x[0] + 0.7152 * x[1] + 0.0722 * x[2]
        let saturation = isMono ? 0 : 1 + (self.saturation - 1) * (self.saturation > 1 ? protect : 1)
        for k in 0..<3 {
            x[k] = luma + (x[k] - luma) * saturation
            // Curva a S: agisce sui mezzitoni e lascia fermi nero e bianco.
            let v = clamp(x[k]), curve = v * v * (3 - 2 * v)
            let flat: Double = 0.5 + (v - 0.5) * 0.7
            let bend: Double = contrast >= 0 ? curve - v : v - flat
            x[k] = v + bend * contrast
            let dark = pow(1 - before, 2), bright = before * before
            let toning: Double = shadows[k] * dark * 1.6 + lights[k] * bright * 1.4
            x[k] += toning * protect
            x[k] = clamp(fade + x[k] * (1 - fade * 1.15))
        }
        return x
    }
}

/// Riassunto dei colori di un'immagine: basta a confrontarne due.
public struct ColorStatistics: Hashable, Sendable {
    /// Luminosità e due assi di colore: media e dispersione.
    public var mean: [Double]
    public var deviation: [Double]
    /// Livelli di nero, medio e bianco, ignorando gli estremi.
    public var black: Double, middle: Double, white: Double
    /// Media dei punti quasi grigi: rivela la dominante.
    public var gray: [Double]

    /// `rgb`: punti dell'immagine, ogni canale 0...1.
    public init?(rgb: [[Double]]) {
        guard rgb.count >= 64 else { return nil }
        let points = rgb.map(Self.split)
        let n = Double(points.count)
        mean = (0..<3).map { k in points.reduce(0) { $0 + $1[k] } / n }
        let m = mean
        deviation = (0..<3).map { k in (points.reduce(0) { $0 + ($1[k] - m[k]) * ($1[k] - m[k]) } / n).squareRoot() }
        let luma = points.map { $0[0] }.sorted()
        black = luma[luma.count / 100]
        middle = luma[luma.count / 2]
        white = luma[luma.count * 99 / 100]
        let neutral = rgb.filter { c in
            let high = c.max()!, low = c.min()!
            return high > 0.15 && high < 0.95 && (high - low) / high < 0.25
        }
        let used = neutral.count > rgb.count / 50 ? neutral : rgb
        gray = (0..<3).map { k in used.reduce(0) { $0 + $1[k] } / Double(used.count) }
    }

    static func split(_ c: [Double]) -> [Double] {
        let y = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        return [y, c[0] - y, c[2] - y]
    }
    static func join(_ p: [Double]) -> [Double] {
        let r = p[1] + p[0], b = p[2] + p[0]
        return [r, (p[0] - 0.2126 * r - 0.0722 * b) / 0.7152, b]
    }
}

public enum ColorMatch {
    /// LUT che dà alla clip i colori di un'altra immagine. I limiti evitano risultati estremi quando
    /// le due scene non si somigliano.
    public static func lut(from source: ColorStatistics, to reference: ColorStatistics, title: String, size: Int = 25) -> CubeLUT {
        let gain = (0..<3).map { k -> Double in
            let ratio = reference.deviation[k] / max(source.deviation[k], 0.01)
            return k == 0 ? min(max(ratio, 0.6), 1.7) : min(max(ratio, 0.5), 1.8)
        }
        var values: [Float] = []
        let n = Double(size - 1)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            let p = ColorStatistics.split([Double(r) / n, Double(g) / n, Double(b) / n])
            var q = (0..<3).map { k in (p[k] - source.mean[k]) * gain[k] + reference.mean[k] }
            // Vicino a nero e bianco la dominante si spegne: ombre e luci restano neutre.
            let edge = min(1, min(p[0], 1 - p[0]) * 6)
            for k in 1...2 { q[k] = p[k] * gain[k] + (q[k] - p[k] * gain[k]) * edge }
            // Anche la luminosità torna ai propri estremi.
            q[0] = q[0] * edge + p[0] * (1 - edge)
            for v in ColorStatistics.join(q) { values.append(Float(min(max(v, 0), 1))) }
        } } }
        return CubeLUT(title: title, size: size, values: values)
    }

    /// Correzione automatica: esposizione, contrasto e bilanciamento del bianco, come valori degli slider.
    public static func automatic(_ s: ColorStatistics) -> [String: Double] {
        let range = max(s.white - s.black, 0.05)
        let contrast = min(max(0.92 / range, 1), 1.35)
        // La mediana ideale dipende dalla scena: si corregge solo metà della distanza.
        let target = s.middle + (0.45 - s.middle) * 0.5
        let exposure = min(max(log2(target / max(s.middle, 0.03)) * 2.2, -1.2), 1.5)
        let cast = (s.gray[0] - s.gray[2]) / max(s.gray.max()!, 0.05)
        return ["exposure": exposure, "contrast": contrast, "temperature": min(max(-cast / 0.3 * 0.7, -0.6), 0.6),
                "saturation": min(max(1 + (0.07 - (s.deviation[1] + s.deviation[2]) / 2) * 2, 0.95), 1.15)]
    }
}
