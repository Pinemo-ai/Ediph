import Foundation

// Elementi grafici generati: particelle, fondi e carte. Sono sticker con un nome speciale,
// quindi spostamento, durata, opacità e keyframe funzionano già.

/// Particelle a tutto schermo. Il disegno dipende solo dal tempo: anteprima ed export coincidono.
public enum AirEffect: String, CaseIterable, Hashable, Sendable {
    case snow, confetti, fireworks, sparkles, hearts, lights, petals, embers

    public var title: String {
        switch self {
        case .snow: "Neve"
        case .confetti: "Coriandoli"
        case .fireworks: "Fuochi"
        case .sparkles: "Scintille"
        case .hearts: "Cuori"
        case .lights: "Luci sfocate"
        case .petals: "Petali"
        case .embers: "Braci"
        }
    }
    public var name: String { "aria.\(rawValue)" }
    public init?(name: String) {
        guard name.hasPrefix("aria.") else { return nil }
        self.init(rawValue: String(name.dropFirst(5)))
    }

    public enum Shape: Hashable, Sendable { case dot, soft, strip, star, heart, petal }
    public struct Particle: Hashable, Sendable {
        /// Centro in frazioni del canvas; misura in frazioni della larghezza.
        public var x, y, size, rotation, opacity: Double
        public var color: RGBA
        public var shape: Shape
    }

    /// Numero pseudocasuale stabile, 0..<1.
    static func noise(_ i: Int, _ k: Int) -> Double {
        let v: Double = sin(Double(i) * 127.1 + Double(k) * 311.7) * 43758.5453
        return v - v.rounded(.down)
    }

    /// `height`: altezza del canvas divisa per la larghezza.
    public func particles(at time: Double, height: Double) -> [Particle] {
        func n(_ i: Int, _ k: Int) -> Double { Self.noise(i, k) }
        /// Posizione che ricomincia da capo uscendo dallo schermo, con un margine ai due lati.
        func loop(_ v: Double) -> Double {
            let span = 1.2, w = (v + 0.1).truncatingRemainder(dividingBy: span)
            return (w < 0 ? w + span : w) - 0.1
        }
        let party = [RGBA(0.93, 0.74, 0.32), RGBA(0.9, 0.9, 0.92), RGBA(0.78, 0.25, 0.27), RGBA(0.24, 0.42, 0.62), RGBA(0.3, 0.55, 0.42)]
        switch self {
        case .snow:
            return (0..<90).map { i in
                let depth: Double = n(i, 1), speed: Double = 0.05 + 0.12 * depth
                let sway: Double = sin(time * (0.5 + n(i, 3)) + Double(i)) * 0.018
                return .init(x: loop(n(i, 2) + sway + time * 0.012), y: loop(n(i, 4) + time * speed), size: 0.004 + 0.014 * depth * depth,
                             rotation: 0, opacity: 0.45 + 0.5 * depth, color: .white, shape: depth > 0.8 ? .soft : .dot)
            }
        case .confetti:
            return (0..<80).map { i in
                let speed: Double = 0.14 + 0.16 * n(i, 1), sway: Double = sin(time * 2 + Double(i)) * 0.03
                return .init(x: loop(n(i, 2) + sway), y: loop(n(i, 3) + time * speed), size: 0.014 + 0.014 * n(i, 4),
                             rotation: time * (2 + 4 * n(i, 5)) + Double(i), opacity: 0.95, color: party[i % party.count], shape: .strip)
            }
        case .fireworks:
            // Una esplosione ogni 0,7 secondi: vive 1,6 secondi, si apre veloce e cade piano.
            var all: [Particle] = []
            let last = Int(time / 0.7)
            for burst in max(0, last - 2)...max(0, last) {
                let age: Double = time - Double(burst) * 0.7
                guard age >= 0, age < 1.6 else { continue }
                let cx: Double = 0.18 + 0.64 * n(burst, 1), cy: Double = 0.12 + 0.34 * n(burst, 2)
                let reach: Double = (0.16 + 0.12 * n(burst, 3)) * (1 - pow(1 - age / 1.6, 3))
                let tint = party[burst % party.count], fade: Double = pow(1 - age / 1.6, 0.7)
                for ray in 0..<28 {
                    for ring in 0..<2 {
                        let angle: Double = (Double(ray) + Double(ring) * 0.5) / 28 * 2 * .pi, r: Double = reach * (ring == 0 ? 1 : 0.6)
                        let fall: Double = 0.05 * age * age
                        all.append(.init(x: cx + cos(angle) * r, y: cy + (sin(angle) * r + fall) / height, size: 0.012 * (0.4 + 0.6 * fade),
                                         rotation: 0, opacity: fade, color: ring == 0 ? tint : .white, shape: .soft))
                    }
                }
            }
            return all
        case .sparkles:
            return (0..<34).map { i in
                let cycle: Double = 1.4 + n(i, 1) * 1.6, phase: Double = time / cycle + n(i, 2), turn = Int(phase.rounded(.down))
                let x = phase - phase.rounded(.down), shine: Double = pow(sin(x * .pi), 3)
                return .init(x: n(i + turn * 53, 3), y: n(i + turn * 53, 4), size: 0.018 + 0.034 * n(i, 5) * shine,
                             rotation: 0, opacity: shine, color: RGBA(1, 0.95, 0.8), shape: .star)
            }
        case .hearts:
            return (0..<22).map { i in
                let speed: Double = 0.07 + 0.09 * n(i, 1), y: Double = loop(1 - n(i, 2) - time * speed)
                return .init(x: loop(n(i, 3) + sin(time + Double(i)) * 0.03), y: y, size: 0.025 + 0.035 * n(i, 4), rotation: sin(time * 1.3 + Double(i)) * 0.25,
                             opacity: 0.85 * min(1, max(0, (y + 0.1) * 3)), color: i % 3 == 0 ? RGBA(1, 0.86, 0.86) : RGBA(0.84, 0.27, 0.33), shape: .heart)
            }
        case .lights:
            return (0..<26).map { i in
                let glow: Double = 0.5 + 0.5 * sin(time * (0.5 + n(i, 1)) + Double(i) * 1.7)
                let warm = [RGBA(1, 0.72, 0.38), RGBA(1, 0.86, 0.62), RGBA(0.95, 0.45, 0.35), RGBA(0.62, 0.76, 1)]
                return .init(x: loop(n(i, 2) + time * 0.006), y: loop(n(i, 3) - time * 0.008), size: 0.05 + 0.11 * n(i, 4), rotation: 0,
                             opacity: 0.1 + 0.28 * glow, color: warm[i % 4], shape: .soft)
            }
        case .petals:
            return (0..<30).map { i in
                let speed: Double = 0.06 + 0.07 * n(i, 1), sway: Double = sin(time * 0.9 + Double(i)) * 0.06
                return .init(x: loop(n(i, 2) + sway + time * 0.02), y: loop(n(i, 3) + time * speed), size: 0.02 + 0.022 * n(i, 4),
                             rotation: time * (0.6 + n(i, 5)) + Double(i), opacity: 0.9, color: i % 2 == 0 ? RGBA(0.97, 0.78, 0.82) : RGBA(1, 0.92, 0.92), shape: .petal)
            }
        case .embers:
            return (0..<54).map { i in
                let speed: Double = 0.1 + 0.2 * n(i, 1), y: Double = loop(1.05 - n(i, 2) - time * speed)
                return .init(x: loop(n(i, 3) + sin(time * 1.6 + Double(i)) * 0.03), y: y, size: 0.004 + 0.008 * n(i, 4), rotation: 0,
                             opacity: 0.35 + 0.6 * abs(sin(time * 3 + Double(i))), color: RGBA(1, 0.55 + 0.25 * n(i, 5), 0.25), shape: .soft)
            }
        }
    }
}

/// Fondi e carte per le composizioni da album.
public enum Paper: Hashable, Sendable {
    public enum Ground: String, CaseIterable, Sendable {
        case cream, kraft, night, wine, pine, black, white
        public var color: RGBA {
            switch self {
            case .cream: RGBA(0.93, 0.905, 0.85)
            case .kraft: RGBA(0.72, 0.585, 0.44)
            case .night: RGBA(0.07, 0.1, 0.17)
            case .wine: RGBA(0.32, 0.07, 0.1)
            case .pine: RGBA(0.07, 0.2, 0.15)
            case .black: RGBA(0.03, 0.03, 0.035)
            case .white: RGBA(0.97, 0.97, 0.965)
            }
        }
        public var isDark: Bool { ![.cream, .kraft, .white].contains(self) }
    }
    public enum Card: String, CaseIterable, Sendable { case polaroid, print, tape, film }

    case ground(Ground)
    /// Finestra per la foto, in frazioni della larghezza del canvas.
    case card(Card, width: Double, height: Double)

    public var name: String {
        switch self {
        case .ground(let g): "fondo.\(g.rawValue)"
        case .card(let c, let w, let h): "carta.\(c.rawValue).\(Int((w * 1000).rounded())).\(Int((h * 1000).rounded()))"
        }
    }
    public init?(name: String) {
        let p = name.split(separator: ".").map(String.init)
        if p.count == 2, p[0] == "fondo", let g = Ground(rawValue: p[1]) { self = .ground(g); return }
        guard p.count == 4, p[0] == "carta", let c = Card(rawValue: p[1]), let w = Int(p[2]), let h = Int(p[3]), w > 0, h > 0, w <= 4000, h <= 4000 else { return nil }
        self = .card(c, width: Double(w) / 1000, height: Double(h) / 1000)
    }

    /// Bordo attorno alla finestra: lati, sopra, sotto (frazioni della larghezza della finestra).
    public static func border(_ card: Card) -> (side: Double, top: Double, bottom: Double) {
        switch card {
        case .polaroid: (0.06, 0.06, 0.2)
        case .print, .tape: (0.045, 0.045, 0.045)
        case .film: (0.1, 0.03, 0.03)
        }
    }
}
