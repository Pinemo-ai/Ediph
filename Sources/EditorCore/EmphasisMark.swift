import Foundation

/// Segni disegnati a mano che si tracciano da soli: frecce, cerchi, sottolineature.
/// Sono sticker con un nome speciale, quindi spostamento, keyframe e inseguimento funzionano già.
public struct EmphasisMark: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case arrow, circle, underline, burst, check, cross, box, scribble
        public var title: String {
            switch self {
            case .arrow: "Freccia"
            case .circle: "Cerchio"
            case .underline: "Sottolinea"
            case .burst: "Raggi"
            case .check: "Spunta"
            case .cross: "Croce"
            case .box: "Riquadro"
            case .scribble: "Scarabocchio"
            }
        }
    }
    public enum Tint: String, CaseIterable, Sendable {
        case yellow, red, white, green, blue
        public var color: RGBA {
            switch self {
            case .yellow: RGBA(1, 0.84, 0.1)
            case .red: RGBA(1, 0.25, 0.25)
            case .white: .white
            case .green: RGBA(0.25, 0.87, 0.45)
            case .blue: RGBA(0.25, 0.65, 1)
            }
        }
    }

    public var kind: Kind
    public var tint: Tint

    public init(_ kind: Kind, _ tint: Tint) { self.kind = kind; self.tint = tint }

    private static let prefix = "segno"
    public init?(name: String) {
        let parts = name.split(separator: ".").map(String.init)
        guard parts.count == 3, parts[0] == Self.prefix, let kind = Kind(rawValue: parts[1]), let tint = Tint(rawValue: parts[2]) else { return nil }
        self.init(kind, tint)
    }
    public var name: String { "\(Self.prefix).\(kind.rawValue).\(tint.rawValue)" }

    /// Larghezza diviso altezza.
    public var aspect: Double {
        switch kind {
        case .underline: 4
        case .box, .circle, .scribble: 1.6
        default: 1
        }
    }

    /// Tratti di penna in coordinate 0...1. `variant` cambia appena il disegno: alternandone due
    /// la linea sembra viva, come nell'animazione a mano.
    func strokes(variant: Int) -> [[Vec2]] {
        func jitter(_ i: Int) -> Vec2 {
            let k = Double(i + variant * 101)
            return Vec2(sin(k * 12.9898) * 0.006, sin(k * 78.233) * 0.006)
        }
        func curve(_ count: Int, _ f: (Double) -> Vec2) -> [Vec2] {
            (0...count).map { i in
                let p = f(Double(i) / Double(count)), j = jitter(i)
                return Vec2(p.x + j.x, p.y + j.y)
            }
        }
        func line(_ a: Vec2, _ b: Vec2) -> [Vec2] {
            curve(10) { t in
                let bend: Double = sin(t * .pi) * 0.015
                return Vec2(a.x + (b.x - a.x) * t + bend, a.y + (b.y - a.y) * t - bend)
            }
        }
        switch kind {
        case .arrow:
            // Un arco verso il basso a destra, poi la punta.
            let shaft = curve(24) { t in Vec2(0.12 + 0.7 * t, 0.15 + 0.7 * t * t) }
            return [shaft, line(Vec2(0.5, 0.86), Vec2(0.83, 0.86)), line(Vec2(0.87, 0.5), Vec2(0.83, 0.86))]
        case .circle:
            // Un giro e un poco, senza chiudersi esattamente: come a penna.
            return [curve(48) { t in
                let angle: Double = -2.2 + t * 2.15 * .pi, radius: Double = 0.41 + 0.035 * t
                return Vec2(0.5 + cos(angle) * radius, 0.5 + sin(angle) * radius)
            }]
        case .underline:
            return [curve(20) { t in Vec2(0.05 + 0.9 * t, 0.42 - 0.12 * sin(t * .pi)) },
                    curve(16) { t in Vec2(0.85 - 0.62 * t, 0.68 + 0.05 * sin(t * .pi)) }]
        case .burst:
            return (0..<8).map { i in
                let angle: Double = Double(i) / 8 * 2 * .pi, c = cos(angle), s = sin(angle)
                return line(Vec2(0.5 + c * 0.24, 0.5 + s * 0.24), Vec2(0.5 + c * 0.44, 0.5 + s * 0.44))
            }
        case .check: return [line(Vec2(0.12, 0.55), Vec2(0.4, 0.84)) + line(Vec2(0.4, 0.84), Vec2(0.9, 0.16)).dropFirst()]
        case .cross: return [line(Vec2(0.15, 0.15), Vec2(0.85, 0.85)), line(Vec2(0.85, 0.15), Vec2(0.15, 0.85))]
        case .box:
            let c = [Vec2(0.07, 0.1), Vec2(0.93, 0.08), Vec2(0.94, 0.91), Vec2(0.06, 0.92), Vec2(0.07, 0.07)]
            return [line(c[0], c[1]) + line(c[1], c[2]).dropFirst() + line(c[2], c[3]).dropFirst() + line(c[3], c[4]).dropFirst()]
        case .scribble:
            return [curve(60) { t in Vec2(0.08 + 0.84 * t, 0.5 + 0.38 * sin(t * 11 * .pi)) }]
        }
    }

    /// La parte già disegnata quando la penna ha percorso `progress` della lunghezza totale.
    public func drawn(progress: Double, variant: Int = 0) -> [[Vec2]] {
        let all = strokes(variant: variant)
        func length(_ a: Vec2, _ b: Vec2) -> Double {
            let dx: Double = (b.x - a.x) * aspect, dy: Double = b.y - a.y
            return (dx * dx + dy * dy).squareRoot()
        }
        let total = all.reduce(0) { sum, s in sum + zip(s, s.dropFirst()).reduce(0) { $0 + length($1.0, $1.1) } }
        var left = total * min(max(progress, 0), 1)
        var result: [[Vec2]] = []
        for stroke in all {
            guard left > 1e-9 else { break }
            var part = [stroke[0]]
            for (a, b) in zip(stroke, stroke.dropFirst()) {
                let l = length(a, b)
                if l >= left {
                    let t = left / max(l, 1e-9)
                    part.append(Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t))
                    left = 0
                    break
                }
                part.append(b)
                left -= l
            }
            result.append(part)
        }
        return result
    }
}

extension Clip {
    /// Stato di un segno di enfasi: si traccia in mezzo secondo e svanisce alla fine.
    public func markState(at time: MediaTime) -> (mark: EmphasisMark, progress: Double, variant: Int, opacity: Double)? {
        guard case .sticker(let name) = content, let mark = EmphasisMark(name: name) else { return nil }
        let t = (time - start).seconds, total = duration.seconds
        let drawing = max(min(0.5, total * 0.4), 0.01), x = min(max(t / drawing, 0), 1)
        // La mano parte veloce e rallenta.
        let eased: Double = 1 - (1 - x) * (1 - x)
        let opacity = min(max((total - t) / max(min(0.2, total / 4), 0.01), 0), 1)
        return (mark, (eased * 24).rounded() / 24, Int(max(t, 0) * 6) % 2, opacity)
    }

    /// Entrata a scatto per immagini e ritagli: supera la misura finale e rientra. Sono keyframe normali.
    public mutating func popIn() {
        let size = transform.scale.value(at: .zero)
        guard duration > .init(seconds: 0.5) else { return }
        transform.scale = .init(size, keyframes: [
            .init(time: .zero, value: size * 0.3, easing: .linear),
            .init(time: .init(seconds: 0.16), value: size * 1.12, easing: .linear),
            .init(time: .init(seconds: 0.26), value: size, easing: .linear),
        ])
    }
}
