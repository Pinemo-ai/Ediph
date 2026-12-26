import Foundation

/// Correzione del mosso: di quanto spostare l'immagine, istante per istante, per seguire un movimento più dolce.
public struct Stabilization: Hashable, Codable, Sendable {
    public enum Strength: String, Codable, Sendable, CaseIterable { case light, medium, tripod }

    /// Tempo del file a cui corrisponde il primo campione, e distanza tra i campioni.
    public var start: Double
    public var step: Double
    /// Percorso misurato della ripresa, in frazioni dell'immagine. Si conserva per cambiare intensità senza rianalizzare.
    public var path: [Vec2]
    public private(set) var strength: Strength
    public private(set) var offsets: [Vec2]
    /// Ingrandimento che nasconde i bordi scoperti dagli spostamenti.
    public private(set) var zoom: Double

    /// `motion`: spostamento dell'immagine da un campione al successivo.
    public init(start: Double, step: Double, motion: [Vec2], strength: Strength = .medium) {
        self.start = start
        self.step = step
        var position = Vec2.zero
        path = [.zero]
        for m in motion {
            position.x += m.x
            position.y += m.y
            path.append(position)
        }
        self.strength = strength
        offsets = []
        zoom = 1
        apply(strength)
    }

    public mutating func apply(_ strength: Strength) {
        self.strength = strength
        // Più larga la finestra, più il movimento volontario si distende; treppiede lo annulla quasi del tutto.
        let (seconds, limit) = switch strength {
        case .light: (0.35, 0.04)
        case .medium: (0.9, 0.08)
        case .tripod: (4.0, 0.14)
        }
        let samples = path.enumerated().map { SubjectSample(time: .init(seconds: Double($0.offset) * step), center: $0.element) }
        let smooth = Reframe.smooth(samples, radius: seconds)
        let raw = zip(smooth, path).map { Vec2($0.center.x - $1.x, $0.center.y - $1.y) }
        // Limite morbido: vicino al bordo la correzione rallenta invece di fermarsi di colpo.
        func soft(_ v: Double) -> Double { limit * tanh(v / limit) }
        offsets = raw.map { Vec2(soft($0.x), soft($0.y)) }
        let largest = offsets.reduce(0) { max($0, abs($1.x), abs($1.y)) }
        zoom = 1 / (1 - 2 * largest)
    }

    public func offset(at time: MediaTime) -> Vec2 {
        guard !offsets.isEmpty, step > 0 else { return .zero }
        let x = min(max((time.seconds - start) / step, 0), Double(offsets.count - 1))
        let i = Int(x)
        return i + 1 < offsets.count ? .interpolate(offsets[i], offsets[i + 1], x - Double(i)) : offsets[i]
    }

    /// Quanto mosso è stato tolto, da 0 a 1: utile a dire se è servito.
    public var gain: Double {
        func jitter(_ p: [Vec2]) -> Double {
            guard p.count > 2 else { return 0 }
            var sum = 0.0
            for i in 1..<(p.count - 1) {
                // Accelerazione: zero in un movimento uniforme.
                let x: Double = p[i - 1].x - 2 * p[i].x + p[i + 1].x
                let y: Double = p[i - 1].y - 2 * p[i].y + p[i + 1].y
                sum += hypot(x, y)
            }
            return sum
        }
        let before = jitter(path), after = jitter(zip(path, offsets).map { Vec2($0.x + $1.x, $0.y + $1.y) })
        return before > 1e-9 ? max(0, 1 - after / before) : 0
    }
}
