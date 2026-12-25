import Foundation

// MARK: - Valori interpolabili

public protocol Interpolatable: Hashable, Codable, Sendable {
    static func interpolate(_ a: Self, _ b: Self, _ t: Double) -> Self
}

extension Double: Interpolatable {
    public static func interpolate(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
}

public struct Vec2: Interpolatable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = Vec2(0, 0)
    public static func interpolate(_ a: Vec2, _ b: Vec2, _ t: Double) -> Vec2 {
        Vec2(.interpolate(a.x, b.x, t), .interpolate(a.y, b.y, t))
    }
}

// MARK: - Curve

/// Andamento tra un keyframe e il successivo.
public enum Easing: Hashable, Codable, Sendable {
    case hold
    case linear
    /// Punti di controllo come in CSS / After Effects: (0,0) e (1,1) sono impliciti.
    case bezier(x1: Double, y1: Double, x2: Double, y2: Double)

    public static let easeInOut = Easing.bezier(x1: 0.42, y1: 0, x2: 0.58, y2: 1)

    /// Progresso trasformato. `y` può uscire da 0...1 per ottenere un rimbalzo (overshoot).
    public func apply(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        switch self {
        case .hold: return x >= 1 ? 1 : 0
        case .linear: return x
        case let .bezier(x1, y1, x2, y2):
            // x1 e x2 limitati a 0...1: la curva resta una funzione del tempo.
            let cx1 = min(max(x1, 0), 1), cx2 = min(max(x2, 0), 1)
            return Self.cubic(Self.solve(x, cx1, cx2), y1, y2)
        }
    }

    private static func cubic(_ t: Double, _ p1: Double, _ p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    /// Trova t tale che X(t) = x: Newton, con bisezione se la derivata si annulla.
    private static func solve(_ x: Double, _ p1: Double, _ p2: Double) -> Double {
        var t = x
        for _ in 0..<8 {
            let error = cubic(t, p1, p2) - x
            if abs(error) < 1e-7 { return t }
            let u = 1 - t
            let slope = 3 * u * u * p1 + 6 * u * t * (p2 - p1) + 3 * t * t * (1 - p2)
            if abs(slope) < 1e-6 { break }
            t -= error / slope
        }
        var low = 0.0, high = 1.0
        t = x
        for _ in 0..<50 {
            let value = cubic(t, p1, p2)
            if abs(value - x) < 1e-7 { break }
            if value < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return t
    }
}

// MARK: - Keyframe

public struct Keyframe<Value: Interpolatable>: Hashable, Codable, Sendable {
    /// Relativo all'inizio della clip. Può essere negativo o oltre la fine: dopo un taglio
    /// i keyframe esterni restano, così la curva visibile non cambia.
    public var time: MediaTime
    public var value: Value
    /// Curva verso il keyframe successivo.
    public var easing: Easing

    public init(time: MediaTime, value: Value, easing: Easing = .easeInOut) {
        self.time = time
        self.value = value
        self.easing = easing
    }
}

/// Qualsiasi parametro dell'app: un valore fisso oppure una sequenza di keyframe.
public struct Animatable<Value: Interpolatable>: Hashable, Codable, Sendable {
    public var base: Value
    public private(set) var keyframes: [Keyframe<Value>]

    public init(_ base: Value, keyframes: [Keyframe<Value>] = []) {
        self.base = base
        self.keyframes = keyframes.sorted { $0.time < $1.time }
    }

    public var isAnimated: Bool { !keyframes.isEmpty }

    public func value(at time: MediaTime) -> Value {
        guard let first = keyframes.first, let last = keyframes.last else { return base }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }
        // Ricerca binaria del primo keyframe successivo a `time`.
        var low = 0, high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        let a = keyframes[low - 1], b = keyframes[low]
        let x = Double((time - a.time).ticks) / Double((b.time - a.time).ticks)
        return .interpolate(a.value, b.value, a.easing.apply(x))
    }

    /// Regola usata dai pannelli: se il parametro è animato, scrive un keyframe nel punto
    /// corrente; altrimenti cambia il valore fisso.
    public mutating func set(_ value: Value, at time: MediaTime) {
        if isAnimated { setKeyframe(value, at: time) } else { base = value }
    }

    public mutating func setKeyframe(_ value: Value, at time: MediaTime, easing: Easing = .easeInOut) {
        if let i = keyframes.firstIndex(where: { $0.time == time }) {
            keyframes[i].value = value
        } else {
            keyframes.append(.init(time: time, value: value, easing: easing))
            keyframes.sort { $0.time < $1.time }
        }
    }

    public mutating func removeKeyframe(at time: MediaTime) {
        if keyframes.count == 1, keyframes[0].time == time { base = keyframes[0].value }
        keyframes.removeAll { $0.time == time }
    }

    func shifted(by delta: MediaTime) -> Self {
        var copy = self
        for i in copy.keyframes.indices { copy.keyframes[i].time += delta }
        return copy
    }
}

// MARK: - Velocità variabile

/// Velocità lungo la clip: lineare a tratti tra i punti.
/// Il tempo sorgente è l'integrale della velocità, calcolato in forma chiusa.
public struct SpeedCurve: Hashable, Codable, Sendable {
    public struct Point: Hashable, Codable, Sendable {
        public var position: Double   // 0...1 sulla durata in timeline
        public var speed: Double      // 1 = normale
        public init(_ position: Double, _ speed: Double) {
            self.position = position
            self.speed = speed
        }
    }

    public static let allowed = 0.1...10.0
    public private(set) var points: [Point]

    public init(points: [Point]) {
        var p = points.map {
            Point(min(max($0.position, 0), 1), min(max($0.speed, Self.allowed.lowerBound), Self.allowed.upperBound))
        }.sorted { $0.position < $1.position }
        if p.isEmpty { p = [.init(0, 1)] }
        if p[0].position > 0 { p.insert(.init(0, p[0].speed), at: 0) }
        if p[p.count - 1].position < 1 { p.append(.init(1, p[p.count - 1].speed)) }
        self.points = p
    }

    public static func constant(_ speed: Double) -> Self { .init(points: [.init(0, speed), .init(1, speed)]) }
    public static let normal = constant(1)

    public var isConstant: Bool { points.allSatisfy { $0.speed == points[0].speed } }
    public var isNormal: Bool { points.allSatisfy { $0.speed == 1 } }

    public func speed(at x: Double) -> Double {
        let x = min(max(x, 0), 1)
        for (a, b) in zip(points, points.dropFirst()) where x <= b.position {
            let w = b.position - a.position
            return w <= 0 ? b.speed : .interpolate(a.speed, b.speed, (x - a.position) / w)
        }
        return points[points.count - 1].speed
    }

    /// ∫ velocità tra 0 e x. `integral(1)` è la velocità media.
    public func integral(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        var sum = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            guard x > a.position else { break }
            let end = min(x, b.position)
            sum += (end - a.position) * (a.speed + speed(at: end)) / 2
        }
        return sum
    }

    public var average: Double { integral(1) }

    /// Divide la curva in due, riportando ogni metà su 0...1.
    public func split(at x: Double) -> (SpeedCurve, SpeedCurve) {
        let x = min(max(x, 1e-9), 1 - 1e-9)
        let mid = speed(at: x)
        let left = points.filter { $0.position < x }.map { Point($0.position / x, $0.speed) } + [Point(1, mid)]
        let right = [Point(0, mid)] + points.filter { $0.position > x }.map { Point(($0.position - x) / (1 - x), $0.speed) }
        return (.init(points: left), .init(points: right))
    }
}
