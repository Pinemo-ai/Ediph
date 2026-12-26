import Foundation

// Tutto ciò che il motore deve sapere, calcolato senza AVFoundation né Metal: per questo
// si può verificare con test veloci.

// MARK: - Segmenti

public enum RenderItem: Hashable, Sendable {
    case layer(Clip)
    case transition(from: Clip, to: Clip, Transition)
    case adjustment(Clip)

    public var clips: [Clip] {
        switch self {
        case .layer(let c), .adjustment(let c): return [c]
        case .transition(let a, let b, _): return [a, b]
        }
    }
}

/// Tratto di timeline in cui l'elenco dei livelli non cambia.
public struct RenderSegment: Hashable, Sendable {
    public var span: TimeSpan
    public var items: [RenderItem]      // dal basso verso l'alto

    public init(span: TimeSpan, items: [RenderItem]) {
        self.span = span
        self.items = items
    }
}

extension Project {
    /// Segmenti contigui da 0 alla fine: AVFoundation rifiuta istruzioni con buchi.
    public func renderSegments() -> [RenderSegment] {
        let visible = tracks.filter { $0.kind != .audio && !$0.isHidden }
        var cuts: Set<MediaTime> = [.zero, duration]
        for clip in visible.flatMap(\.clips) {
            cuts.insert(clip.start)
            cuts.insert(clip.span.end)
        }
        let sorted = cuts.sorted()
        return zip(sorted, sorted.dropFirst()).map { start, end in
            RenderSegment(span: .init(from: start, to: end), items: visible.compactMap { track in
                let active = track.clips.filter { $0.span.contains(start) }
                guard let top = active.last else { return nil }
                if active.count > 1, let transition = top.transitionIn {
                    return .transition(from: active[active.count - 2], to: top, transition)
                }
                return top.content == .adjustment ? .adjustment(top) : .layer(top)
            })
        }
    }

    /// Firma di ciò che richiede di ricostruire la composizione. Se non cambia (si muove uno
    /// slider, si scrive un testo) basta sostituire le istruzioni, senza interrompere il player.
    public var structureKey: Int {
        var h = Hasher()
        h.combine(duration)
        for track in tracks {
            h.combine(track.isMuted)
            h.combine(track.isHidden)
            h.combine(track.kind)
            for c in track.clips {
                // Testi, sticker e immagini si disegnano: non passano dal decodificatore.
                guard let m = c.media, let asset = media[m.assetID], asset.kind != .image else { continue }
                h.combine(c.id); h.combine(m); h.combine(asset.relativePath); h.combine(asset.proxyPath)
                h.combine(c.start); h.combine(c.duration); h.combine(c.speed)
            }
        }
        return h.finalize()
    }
}

// MARK: - Corsie di decodifica

public enum LaneAllocator {
    /// Assegna ogni clip alla prima corsia libera. Le tracce visibili all'utente sono
    /// illimitate, ma ogni traccia di `AVMutableComposition` attiva può costare un
    /// decodificatore: qui se ne usano quante sono le clip davvero simultanee.
    public static func allocate(_ clips: [Clip]) -> [Clip.ID: Int] {
        var laneEnds: [MediaTime] = []
        var result: [Clip.ID: Int] = [:]
        for clip in clips.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
            if let lane = laneEnds.firstIndex(where: { $0 <= clip.start }) {
                laneEnds[lane] = clip.span.end
                result[clip.id] = lane
            } else {
                result[clip.id] = laneEnds.count
                laneEnds.append(clip.span.end)
            }
        }
        return result
    }
}

// MARK: - Velocità e volume a tratti

public struct SpeedSegment: Hashable, Sendable {
    public var source: TimeSpan
    public var target: TimeSpan     // tempo di timeline
}

public struct VolumeRamp: Hashable, Sendable {
    public var span: TimeSpan
    public var from: Double
    public var to: Double
}

extension Clip {
    /// `scaleTimeRange` accetta solo velocità costante: la rampa diventa una serie di tratti.
    public func speedSegments(steps: Int = 24) -> [SpeedSegment] {
        guard let media, duration > .zero else { return [] }
        if speed.isConstant { return [.init(source: media.sourceRange, target: span)] }
        var result: [SpeedSegment] = []
        var t0 = MediaTime.zero, s0 = media.sourceRange.start
        for i in 1...steps {
            let last = i == steps
            let t1 = last ? duration : duration.scaled(by: Double(i) / Double(steps))
            let s1 = last ? media.sourceRange.end : (sourceTime(atLocal: t1) ?? s0)
            if t1 > t0, s1 > s0 {
                result.append(.init(source: .init(from: s0, to: s1),
                                    target: .init(from: start + t0, to: start + t1)))
                t0 = t1
                s0 = s1
            }
        }
        return result
    }

    /// `fadeOut`: durata della transizione verso la clip successiva (dissolvenza incrociata).
    public func volumeRamps(fadeOut: MediaTime = .zero, step: Double = 0.05) -> [VolumeRamp] {
        let fadeIn = max(self.fadeIn ?? .zero, transitionIn?.duration ?? .zero)
        let fadeOut = max(self.fadeOut ?? .zero, fadeOut)
        guard volume.isAnimated || fadeIn > .zero || fadeOut > .zero else {
            return [.init(span: span, from: volume.base, to: volume.base)]
        }
        let count = max(1, Int((duration.seconds / step).rounded(.up)))
        func level(_ local: MediaTime) -> Double {
            var v = volume.value(at: local)
            if fadeIn > .zero, local < fadeIn { v *= Double(local.ticks) / Double(fadeIn.ticks) }
            let left = duration - local
            if fadeOut > .zero, left < fadeOut { v *= Double(left.ticks) / Double(fadeOut.ticks) }
            return max(0, v)
        }
        return (0..<count).map { i in
            let a = duration.scaled(by: Double(i) / Double(count))
            let b = duration.scaled(by: Double(i + 1) / Double(count))
            return .init(span: .init(from: start + a, to: start + b), from: level(a), to: level(b))
        }
    }
}

// MARK: - Geometria

/// Matrice affine con la stessa convenzione di CGAffineTransform.
public struct Affine: Hashable, Sendable {
    public var a, b, c, d, tx, ty: Double
    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    public static let identity = Affine(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
    public static func translation(_ x: Double, _ y: Double) -> Affine { .init(a: 1, b: 0, c: 0, d: 1, tx: x, ty: y) }
    public static func scale(_ x: Double, _ y: Double) -> Affine { .init(a: x, b: 0, c: 0, d: y, tx: 0, ty: 0) }
    public static func rotation(_ r: Double) -> Affine { .init(a: cos(r), b: sin(r), c: -sin(r), d: cos(r), tx: 0, ty: 0) }

    /// Applica prima `self`, poi `next`.
    public func then(_ n: Affine) -> Affine {
        .init(a: a * n.a + b * n.c, b: a * n.b + b * n.d,
              c: c * n.a + d * n.c, d: c * n.b + d * n.d,
              tx: tx * n.a + ty * n.c + n.tx, ty: tx * n.b + ty * n.d + n.ty)
    }
    public func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty) }

    /// nil se la matrice è degenere (scala 0).
    public var inverse: Affine? {
        let det = a * d - b * c
        guard abs(det) > 1e-12 else { return nil }
        return .init(a: d / det, b: -b / det, c: -c / det, d: a / det,
                     tx: (c * ty - d * tx) / det, ty: (b * tx - a * ty) / det)
    }
}

// MARK: - Valori risolti per un fotogramma

public struct ColorGrade: Hashable, Sendable {
    public var lift = [0.0, 0, 0]
    public var gamma = [1.0, 1, 1]
    public var gain = [1.0, 1, 1]
    public var exposure = 0.0      // stop
    public var contrast = 1.0
    public var saturation = 1.0
    public var temperature = 0.0   // -1 freddo ... +1 caldo
    public init() {}

    init(_ p: [String: Animatable<Double>], at t: MediaTime) {
        func v(_ key: String, _ fallback: Double) -> Double { p[key]?.value(at: t) ?? fallback }
        lift = ["r", "g", "b"].map { v("lift.\($0)", 0) }
        gamma = ["r", "g", "b"].map { max(0.05, v("gamma.\($0)", 1)) }
        gain = ["r", "g", "b"].map { v("gain.\($0)", 1) }
        exposure = v("exposure", 0)
        contrast = v("contrast", 1)
        saturation = v("saturation", 1)
        temperature = v("temperature", 0)
    }
}

/// Spostamento aggiuntivo dovuto all'animazione d'ingresso o d'uscita.
public struct LayerMotion: Hashable, Sendable {
    public var offset = Vec2.zero
    public var scale = 1.0
    public var opacity = 1.0
    public var rotation = 0.0
    public init() {}
}

extension Clip {
    public func effect(_ kind: Effect.Kind) -> Effect? {
        effects.first { $0.kind == kind && $0.isEnabled }
    }

    /// Valore di un parametro a un istante della timeline.
    public func value(_ kind: Effect.Kind, _ key: String = "amount", default fallback: Double = 0,
                      at time: MediaTime) -> Double {
        effect(kind)?.parameters[key]?.value(at: time - start) ?? fallback
    }

    public mutating func editEffect(_ kind: Effect.Kind, _ change: (inout Effect) -> Void) {
        if let i = effects.firstIndex(where: { $0.kind == kind }) {
            change(&effects[i])
        } else {
            var effect = Effect(kind: kind)
            change(&effect)
            effects.append(effect)
        }
    }

    public mutating func removeEffect(_ kind: Effect.Kind) { effects.removeAll { $0.kind == kind } }

    /// Tutti gli istanti (relativi alla clip) in cui esiste almeno un keyframe visibile.
    public var keyframeTimes: [MediaTime] {
        var times = Set(opacity.keyframes.map(\.time) + volume.keyframes.map(\.time)
            + transform.position.keyframes.map(\.time) + transform.scale.keyframes.map(\.time)
            + transform.rotation.keyframes.map(\.time))
        for effect in effects { for p in effect.parameters.values { times.formUnion(p.keyframes.map(\.time)) } }
        return times.filter { $0 >= .zero && $0 <= duration }.sorted()
    }

    /// Il rombo dell'interfaccia: aggiunge o toglie un keyframe su posizione, scala, rotazione e opacità.
    public mutating func toggleTransformKeyframe(at local: MediaTime, tolerance: MediaTime) {
        let near = transform.scale.keyframes.first { abs(($0.time - local).ticks) <= tolerance.ticks }
        if let time = near?.time {
            transform.position.removeKeyframe(at: time)
            transform.scale.removeKeyframe(at: time)
            transform.rotation.removeKeyframe(at: time)
            opacity.removeKeyframe(at: time)
        } else {
            transform.position.setKeyframe(transform.position.value(at: local), at: local)
            transform.scale.setKeyframe(transform.scale.value(at: local), at: local)
            transform.rotation.setKeyframe(transform.rotation.value(at: local), at: local)
            opacity.setKeyframe(opacity.value(at: local), at: local)
        }
    }

    public func colorGrade(at time: MediaTime) -> ColorGrade {
        guard let e = effects.first(where: { $0.kind == .colorGrade && $0.isEnabled }) else { return .init() }
        return ColorGrade(e.parameters, at: time - start)
    }

    /// Porta le coordinate del canvas (0...1, y verso il basso) in quelle del file sorgente.
    /// Lo shader ragiona al contrario: per ogni pixel chiede "da dove leggo?".
    ///
    /// `native`: il contenuto è già disegnato a misura di canvas (testo) e non va adattato.
    public func canvasToSourceUV(at time: MediaTime, sourceSize: Vec2, preferred: Affine, canvasSize: Vec2,
                                 native: Bool = false, motion: LayerMotion = .init()) -> Affine? {
        let local = time - start
        // 1. Raddrizza il video (l'iPhone registra in orizzontale e allega una rotazione).
        let corners = [Vec2(0, 0), Vec2(sourceSize.x, 0), Vec2(0, sourceSize.y), sourceSize].map(preferred.apply)
        let minX = corners.map(\.x).min()!, maxX = corners.map(\.x).max()!
        let minY = corners.map(\.y).min()!, maxY = corners.map(\.y).max()!
        guard maxX > minX, maxY > minY else { return nil }
        // 2. Adatta al canvas, poi applica scala, rotazione e posizione dell'utente.
        let base = native ? 1 : min(canvasSize.x / (maxX - minX), canvasSize.y / (maxY - minY))
        let fit = base * transform.scale.value(at: local) * motion.scale
        var position = transform.position.value(at: local)
        position.x += motion.offset.x
        position.y += motion.offset.y
        // La stabilizzazione muove l'immagine già raddrizzata, prima di qualunque scelta dell'utente.
        var steady = Vec2.zero, zoom = 1.0
        if let correction = media?.steady, let source = sourceTime(atLocal: local.clamped(.zero, duration)) {
            steady = correction.offset(at: source)
            zoom = correction.zoom
        }
        let forward = Affine.scale(sourceSize.x, sourceSize.y)          // UV -> pixel
            .then(preferred)
            .then(.translation(-(minX + maxX) / 2, -(minY + maxY) / 2)) // centro nell'origine
            .then(.translation(steady.x * (maxX - minX), steady.y * (maxY - minY)))
            .then(.scale(fit * zoom, fit * zoom))
            .then(.rotation(transform.rotation.value(at: local) + motion.rotation))
            .then(.translation(canvasSize.x * (0.5 + position.x), canvasSize.y * (0.5 + position.y)))
            .then(.scale(1 / canvasSize.x, 1 / canvasSize.y))           // pixel -> 0...1
        return forward.inverse
    }
}
