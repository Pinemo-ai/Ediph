import Foundation

// MARK: - Volti nel tempo

/// Punti di un volto in un fotogramma, in frazioni dell'immagine raddrizzata (origine in alto a sinistra).
public struct FaceSample: Hashable, Sendable {
    public var time: MediaTime          // relativo all'inizio della clip
    public var left: Vec2               // l'occhio più a sinistra nell'immagine
    public var right: Vec2
    public init(time: MediaTime, left: Vec2, right: Vec2) { self.time = time; self.left = left; self.right = right }
    var middle: Vec2 { Vec2((left.x + right.x) / 2, (left.y + right.y) / 2) }
    var size: Double { hypot(right.x - left.x, right.y - left.y) }
}

/// Distingue le persone: ogni volto si unisce al percorso più vicino.
public struct FaceTracker: Sendable {
    public private(set) var paths: [[FaceSample]] = []
    public init() {}

    public mutating func add(_ faces: [FaceSample]) {
        // Tutte le coppie possibili, dalla più vicina: con due persone che si avvicinano nessuna ruba il percorso all'altra.
        var pairs: [(path: Int, face: Int, distance: Double)] = []
        for (p, path) in paths.enumerated() {
            guard let last = path.last else { continue }
            for (f, face) in faces.enumerated() {
                let gap = (face.time - last.time).seconds
                let distance = hypot(face.middle.x - last.middle.x, face.middle.y - last.middle.y)
                if gap < 1.5, distance < max(last.size, face.size) * (1.5 + gap * 2) { pairs.append((p, f, distance)) }
            }
        }
        var usedPaths: Set<Int> = [], usedFaces: Set<Int> = []
        for pair in pairs.sorted(by: { $0.distance < $1.distance }) where !usedPaths.contains(pair.path) && !usedFaces.contains(pair.face) {
            paths[pair.path].append(faces[pair.face])
            usedPaths.insert(pair.path)
            usedFaces.insert(pair.face)
        }
        for (f, face) in faces.enumerated() where !usedFaces.contains(f) { paths.append([face]) }
    }

    /// Dal volto più presente e grande al meno; le apparizioni di un attimo si scartano.
    public func people(minimum: Int = 4) -> [[FaceSample]] {
        func weight(_ path: [FaceSample]) -> Double { path.reduce(0) { $0 + $1.size } }
        return paths.filter { $0.count >= minimum }.sorted { weight($0) > weight($1) }
    }
}

// MARK: - Accessori

/// Accessori disegnati che si indossano: seguono posizione, distanza e inclinazione del volto.
/// Sono sticker con un nome speciale, quindi si spostano, si copiano e si animano come gli altri.
public enum FaceProp: String, CaseIterable, Sendable {
    case glasses, sunglasses, heartEyes, cat, bunny, crown, halo, partyHat, topHat, flowers, mustache, clown

    public var title: String {
        switch self {
        case .glasses: "Occhiali"
        case .sunglasses: "Da sole"
        case .heartEyes: "Cuori"
        case .cat: "Gatto"
        case .bunny: "Coniglio"
        case .crown: "Corona"
        case .halo: "Aureola"
        case .partyHat: "Festa"
        case .topHat: "Cilindro"
        case .flowers: "Fiori"
        case .mustache: "Baffi"
        case .clown: "Pagliaccio"
        }
    }

    private static let prefix = "volto."
    public init?(name: String) {
        guard name.hasPrefix(Self.prefix) else { return nil }
        self.init(rawValue: String(name.dropFirst(Self.prefix.count)))
    }
    public var name: String { Self.prefix + rawValue }

    /// Una forma piena, o solo la linea se `line` è maggiore di zero.
    public struct Shape: Hashable, Sendable {
        public var points: [Vec2]
        public var color: RGBA
        public var line: Double
        public var isClosed: Bool
    }

    /// Spazio occupato, con il centro degli occhi nell'origine e la loro distanza come unità.
    public struct Box: Hashable, Sendable {
        public var x, y, width, height: Double
        public var center: Vec2 { Vec2(x + width / 2, y + height / 2) }
    }

    public var box: Box {
        let points = shapes.flatMap { s in s.points.flatMap { [Vec2($0.x - s.line / 2, $0.y - s.line / 2), Vec2($0.x + s.line / 2, $0.y + s.line / 2)] } }
        let left = (points.map(\.x).min() ?? 0) - 0.06, right = (points.map(\.x).max() ?? 1) + 0.06
        let top = (points.map(\.y).min() ?? 0) - 0.06, bottom = (points.map(\.y).max() ?? 1) + 0.06
        return Box(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Dal basso verso l'alto. Riferimenti di un volto medio: naso a 0,65, bocca a 1,1, mento a 1,8, attaccatura dei capelli a -1,1.
    public var shapes: [Shape] {
        let black = RGBA(0.09, 0.09, 0.11), white = RGBA(1, 1, 1), pink = RGBA(1, 0.62, 0.72), gold = RGBA(1, 0.78, 0.16), red = RGBA(0.93, 0.16, 0.22)
        func fill(_ p: [Vec2], _ c: RGBA) -> Shape { Shape(points: p, color: c, line: 0, isClosed: true) }
        func line(_ p: [Vec2], _ c: RGBA, _ w: Double, closed: Bool = false) -> Shape { Shape(points: p, color: c, line: w, isClosed: closed) }
        func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, turn: Double = 0) -> [Vec2] {
            (0..<36).map { i in
                let a: Double = Double(i) / 36 * 2 * .pi, px: Double = cos(a) * rx, py: Double = sin(a) * ry
                return Vec2(x + px * cos(turn) - py * sin(turn), y + px * sin(turn) + py * cos(turn))
            }
        }
        /// Curva morbida che passa per tutti i punti.
        func smooth(_ p: [Vec2], closed: Bool = true) -> [Vec2] {
            let n = p.count
            func at(_ i: Int) -> Vec2 { closed ? p[(i + n) % n] : p[min(max(i, 0), n - 1)] }
            return (0..<(closed ? n : n - 1)).flatMap { i in
                (0..<8).map { k -> Vec2 in
                    let t = Double(k) / 8, a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
                    func f(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                        let m: Double = 2 * b + (c - a) * t
                        let q: Double = (2 * a - 5 * b + 4 * c - d) * t * t
                        let r: Double = (3 * b - a - 3 * c + d) * t * t * t
                        return 0.5 * (m + q + r)
                    }
                    return Vec2(f(a.x, b.x, c.x, d.x), f(a.y, b.y, c.y, d.y))
                }
            } + (closed ? [] : [p[n - 1]])
        }
        func mirrored(_ s: [Shape]) -> [Shape] { s + s.map { var m = $0; m.points = $0.points.map { Vec2(-$0.x, $0.y) }; return m } }
        func heart(_ x: Double, _ y: Double, _ r: Double) -> [Vec2] {
            (0..<40).map { i in
                let a: Double = Double(i) / 40 * 2 * .pi, s = sin(a)
                let dy: Double = 13 * cos(a) - 5 * cos(2 * a) - 2 * cos(3 * a) - cos(4 * a)
                return Vec2(x + r * s * s * s, y - r * dy / 16)
            }
        }

        switch self {
        case .glasses:
            return mirrored([fill(oval(0.52, 0.02, 0.4, 0.36), RGBA(0.8, 0.92, 1, 0.22)), line(oval(0.52, 0.02, 0.4, 0.36), black, 0.09, closed: true),
                             line([Vec2(0.92, -0.05), Vec2(1.22, -0.12)], black, 0.09)])
                + [line(smooth([Vec2(-0.14, -0.04), Vec2(0, -0.1), Vec2(0.14, -0.04)], closed: false), black, 0.09)]
        case .sunglasses:
            let lens = smooth([Vec2(0.1, -0.26), Vec2(0.5, -0.33), Vec2(0.98, -0.28), Vec2(0.94, 0.12), Vec2(0.62, 0.38), Vec2(0.26, 0.3), Vec2(0.1, 0.02)])
            return mirrored([fill(lens, black), fill([Vec2(0.3, -0.2), Vec2(0.46, -0.22), Vec2(0.34, 0.12), Vec2(0.24, 0.05)], RGBA(1, 1, 1, 0.28)),
                             line([Vec2(0.95, -0.2), Vec2(1.24, -0.16)], black, 0.12)]) + [line([Vec2(-0.14, -0.2), Vec2(0.14, -0.2)], black, 0.14)]
        case .heartEyes: return mirrored([fill(heart(0.52, 0.04, 0.44), red), fill(oval(0.36, -0.14, 0.09, 0.06, turn: -0.6), RGBA(1, 1, 1, 0.75))])
        case .cat:
            let fur = RGBA(0.22, 0.2, 0.24)
            return mirrored([fill([Vec2(0.42, -1.2), Vec2(0.98, -2.12), Vec2(1.24, -0.96)], fur), fill([Vec2(0.62, -1.24), Vec2(0.96, -1.82), Vec2(1.1, -1.08)], pink),
                             line([Vec2(0.42, 0.74), Vec2(1.35, 0.6)], white, 0.045), line([Vec2(0.42, 0.86), Vec2(1.38, 0.88)], white, 0.045),
                             line([Vec2(0.42, 0.98), Vec2(1.3, 1.14)], white, 0.045)])
                + [fill(smooth([Vec2(-0.2, 0.58), Vec2(0, 0.54), Vec2(0.2, 0.58), Vec2(0.08, 0.76), Vec2(0, 0.8), Vec2(-0.08, 0.76)]), RGBA(1, 0.45, 0.55))]
        case .bunny:
            return mirrored([fill(oval(0.5, -2.05, 0.3, 0.95, turn: 0.16), white), fill(oval(0.5, -2.02, 0.15, 0.72, turn: 0.16), pink)])
                + [fill(smooth([Vec2(-0.18, 0.6), Vec2(0, 0.56), Vec2(0.18, 0.6), Vec2(0, 0.78)]), pink),
                   fill([Vec2(-0.16, 1.2), Vec2(-0.01, 1.2), Vec2(-0.02, 1.48), Vec2(-0.14, 1.46)], white), fill([Vec2(0.01, 1.2), Vec2(0.16, 1.2), Vec2(0.14, 1.46), Vec2(0.02, 1.48)], white)]
        case .crown:
            let base = [Vec2(-1.02, -1.1), Vec2(-1.2, -2.0), Vec2(-0.62, -1.62), Vec2(0, -2.3), Vec2(0.62, -1.62), Vec2(1.2, -2.0), Vec2(1.02, -1.1), Vec2(0, -0.98)]
            return [fill(base, gold), fill([Vec2(-1.02, -1.1), Vec2(-1.06, -1.3), Vec2(0, -1.2), Vec2(1.06, -1.3), Vec2(1.02, -1.1), Vec2(0, -0.98)], RGBA(0.86, 0.56, 0.08)),
                    fill(oval(0, -1.52, 0.14, 0.17), red), fill(oval(-0.62, -1.4, 0.1, 0.12), RGBA(0.2, 0.5, 0.95)), fill(oval(0.62, -1.4, 0.1, 0.12), RGBA(0.2, 0.5, 0.95)),
                    fill(oval(0, -2.34, 0.11, 0.11), gold), fill(oval(-1.2, -2.04, 0.1, 0.1), gold), fill(oval(1.2, -2.04, 0.1, 0.1), gold)]
        case .halo: return [line(oval(0, -2.1, 0.95, 0.25), RGBA(1, 0.9, 0.4, 0.35), 0.3, closed: true), line(oval(0, -2.1, 0.95, 0.25), RGBA(1, 0.93, 0.6), 0.13, closed: true)]
        case .partyHat:
            func side(_ y: Double) -> Double { (y + 2.75) / 1.65 * 0.78 }
            let bands = [(-2.2, -1.95), (-1.7, -1.4)].map { a, b in
                fill([Vec2(-side(a), a), Vec2(side(a), a - 0.08), Vec2(side(b), b - 0.08), Vec2(-side(b), b)], RGBA(1, 0.85, 0.2))
            }
            return [fill([Vec2(0, -2.75), Vec2(0.78, -1.1), Vec2(0, -1.0), Vec2(-0.78, -1.1)], RGBA(0.2, 0.55, 0.95))] + bands
                + [fill(oval(0, -2.75, 0.2, 0.2), RGBA(1, 0.35, 0.55))]
        case .topHat:
            return [fill([Vec2(-0.86, -2.6), Vec2(0.86, -2.6), Vec2(0.78, -1.2), Vec2(-0.78, -1.2)], black), fill(oval(0, -2.6, 0.86, 0.14), RGBA(0.2, 0.2, 0.24)),
                    fill([Vec2(-0.795, -1.5), Vec2(0.795, -1.5), Vec2(0.78, -1.2), Vec2(-0.78, -1.2)], red), fill(oval(0, -1.14, 1.4, 0.2), black)]
        case .flowers:
            let colors = [pink, RGBA(1, 0.85, 0.35), white, RGBA(0.75, 0.6, 1), RGBA(1, 0.5, 0.45)]
            var result: [Shape] = [line(smooth([Vec2(-1.15, -0.85), Vec2(-0.6, -1.22), Vec2(0, -1.34), Vec2(0.6, -1.22), Vec2(1.15, -0.85)], closed: false), RGBA(0.3, 0.55, 0.3), 0.1)]
            for i in 0..<7 {
                let t: Double = Double(i) / 6 * 2 - 1, x: Double = t * 1.12, y: Double = -1.36 + 0.48 * t * t, r: Double = i % 2 == 0 ? 0.2 : 0.16
                for k in 0..<5 {
                    let a: Double = Double(k) / 5 * 2 * .pi + Double(i)
                    result.append(fill(oval(x + cos(a) * r * 0.75, y + sin(a) * r * 0.75, r * 0.62, r * 0.62), colors[i % 5]))
                }
                result.append(fill(oval(x, y, r * 0.42, r * 0.42), RGBA(0.98, 0.7, 0.1)))
            }
            return result
        case .mustache:
            return mirrored([fill(smooth([Vec2(-0.02, 0.8), Vec2(0.26, 0.76), Vec2(0.55, 0.92), Vec2(0.9, 0.74), Vec2(0.82, 1.0), Vec2(0.5, 1.12), Vec2(0.18, 1.04), Vec2(-0.02, 0.96)]), RGBA(0.2, 0.12, 0.08))])
        case .clown:
            let curls = [Vec2(1.2, -0.75), Vec2(1.42, -0.4), Vec2(1.45, 0), Vec2(1.3, 0.35), Vec2(1.12, -0.35)]
            return mirrored(curls.map { fill(oval($0.x, $0.y, 0.34, 0.34), RGBA(1, 0.42, 0.12)) })
                + [fill(oval(0, 0.6, 0.27, 0.27), red), fill(oval(-0.09, 0.5, 0.07, 0.05, turn: -0.5), RGBA(1, 1, 1, 0.8))]
        }
    }

    /// Larghezza del disegno a scala 1, in frazione della larghezza del canvas.
    public static let baseWidth = 0.4
}

extension Clip {
    /// Fa indossare l'accessorio: scrive keyframe normali di posizione, scala e rotazione.
    /// `path`: occhi sul canvas (0...1) in tempo timeline.
    public mutating func wear(_ prop: FaceProp, path: [FaceSample], canvas: Vec2) {
        guard !path.isEmpty else { return }
        let box = prop.box
        // Posizione, dimensione e inclinazione hanno ritmi diversi: ognuna tiene solo i keyframe che le servono.
        var positions: [SubjectSample] = [], shapes: [SubjectSample] = []
        for s in path {
            let dx: Double = (s.right.x - s.left.x) * canvas.x, dy: Double = (s.right.y - s.left.y) * canvas.y
            let unit = max(hypot(dx, dy), 1), angle = atan2(dy, dx)
            let ox: Double = box.center.x * unit, oy: Double = box.center.y * unit
            let x: Double = s.middle.x + (ox * cos(angle) - oy * sin(angle)) / canvas.x
            let y: Double = s.middle.y + (ox * sin(angle) + oy * cos(angle)) / canvas.y
            let time = s.time - start
            positions.append(.init(time: time, center: Vec2(x - 0.5, y - 0.5)))
            shapes.append(.init(time: time, center: Vec2(box.width * unit / (canvas.x * FaceProp.baseWidth), angle)))
        }
        let route = Reframe.simplify(Reframe.smooth(positions, radius: 0.05), tolerance: 0.0025)
        let how = Reframe.simplify(Reframe.smooth(shapes, radius: 0.1), tolerance: 0.012)
        transform.position = .init(route[0].center, keyframes: route.map { .init(time: $0.time, value: $0.center, easing: .linear) })
        transform.scale = .init(how[0].center.x, keyframes: how.map { .init(time: $0.time, value: $0.center.x, easing: .linear) })
        transform.rotation = .init(how[0].center.y, keyframes: how.map { .init(time: $0.time, value: $0.center.y, easing: .linear) })

        // Quando il volto non si vede, l'accessorio non resta sospeso in aria.
        var shown: [Keyframe<Double>] = []
        for (a, b) in zip(path, path.dropFirst()) where (b.time - a.time).seconds > 0.45 {
            shown.append(.init(time: a.time - start + .init(seconds: 0.1), value: 0, easing: .hold))
            shown.append(.init(time: b.time - start, value: 1, easing: .hold))
        }
        opacity = .init(1, keyframes: shown.isEmpty ? [] : [.init(time: .zero, value: 1, easing: .hold)] + shown)
    }
}
