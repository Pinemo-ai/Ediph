import Foundation

extension Effect.Kind {
    public static let vhs = Self(rawValue: "fx.vhs")
    public static let halftone = Self(rawValue: "fx.halftone")
    public static let glow = Self(rawValue: "fx.glow")
    public static let lightLeak = Self(rawValue: "fx.lightLeak")
    public static let kaleidoscope = Self(rawValue: "fx.kaleidoscope")
    public static let mirror = Self(rawValue: "fx.mirror")
    public static let lens = Self(rawValue: "fx.lens")
    public static let wave = Self(rawValue: "fx.wave")
    public static let neon = Self(rawValue: "fx.neon")
    public static let posterize = Self(rawValue: "fx.posterize")
    public static let thermal = Self(rawValue: "fx.thermal")
    public static let oldFilm = Self(rawValue: "fx.oldFilm")
    public static let zoom = Self(rawValue: "fx.zoom")
    public static let shake = Self(rawValue: "fx.shake")
    public static let strobe = Self(rawValue: "fx.strobe")
    public static let miniature = Self(rawValue: "fx.miniature")
    public static let crt = Self(rawValue: "fx.crt")
    public static let duotone = Self(rawValue: "fx.duotone")
    public static let water = Self(rawValue: "fx.water")
    /// Parametri: hue, width, amount.
    public static let oneColor = Self(rawValue: "fx.oneColor")
    /// Parametri: smooth, light, warmth.
    public static let retouch = Self(rawValue: "skin.retouch")
    /// Filtro pronto: il nome sta in `resource`, l'intensità in `amount`.
    public static let look = Self(rawValue: "color.look")
    /// Parametri: r, g, b, tolerance, soft, spill.
    public static let chromaKey = Self(rawValue: "key.chroma")
}

public struct EffectInfo: Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case look = "Atmosfera", light = "Luce", distortion = "Distorsione", retro = "Retrò", motion = "Movimento", art = "Artistici"
    }
    public var kind: Effect.Kind
    public var title: String
    public var group: Group
    /// Guarda solo il colore del punto: si può usare anche su un livello di regolazione.
    public var worksOnAdjustment: Bool

    init(_ kind: Effect.Kind, _ title: String, _ group: Group, _ worksOnAdjustment: Bool = false) {
        self.kind = kind
        self.title = title
        self.group = group
        self.worksOnAdjustment = worksOnAdjustment
    }

    /// Effetti con un solo parametro, `amount`, da 0 a 1.
    public static let all: [EffectInfo] = [
        .init(.blur, "Sfocatura", .look), .init(.sharpen, "Nitidezza", .look), .init(.vignette, "Vignettatura", .look, true),
        .init(.miniature, "Miniatura", .look), .init(.duotone, "Due colori", .look, true),
        .init(.glow, "Bagliore", .light), .init(.lightLeak, "Luce filtrante", .light, true), .init(.strobe, "Stroboscopio", .light, true),
        .init(.lens, "Lente", .distortion), .init(.wave, "Onde", .distortion), .init(.mirror, "Specchio", .distortion),
        .init(.kaleidoscope, "Caleidoscopio", .distortion), .init(.water, "Riflesso d'acqua", .distortion),
        .init(.grain, "Grana", .retro, true), .init(.vhs, "Videocassetta", .retro), .init(.crt, "Tubo catodico", .retro),
        .init(.oldFilm, "Pellicola antica", .retro, true),
        .init(.zoom, "Zoom", .motion), .init(.shake, "Tremolio", .motion), .init(.rgbSplit, "Separa RGB", .motion),
        .init(.neon, "Neon", .art), .init(.halftone, "Retino", .art, true), .init(.posterize, "Manifesto", .art, true),
        .init(.thermal, "Termico", .art, true), .init(.pixelate, "Pixel", .art),
    ]
}

extension Transition.Kind {
    public static let groups: [(title: String, items: [(title: String, kind: Transition.Kind)])] = [
        ("Classiche", [("Dissolvenza", .dissolve), ("Nero", .fadeBlack), ("Lampo", .flash), ("Fuori fuoco", .defocus),
                       ("Tendina", .wipe), ("Diagonale", .diagonal), ("Orologio", .clock), ("Iride", .iris)]),
        ("Movimento", [("Zoom", .zoomBlur), ("Frusta", .whip), ("Rullo", .filmRoll), ("Vortice", .spin), ("Scossa", .shake), ("Elastico", .stretch),
                       ("Sinistra", .slide), ("Destra", .slideRight), ("Alto", .slideUp), ("Basso", .slideDown)]),
        ("Forme", [("Cubo", .cube), ("Carta", .flip), ("Porte", .doors), ("Strisce", .strips), ("Veneziana", .blinds),
                   ("Scacchiera", .checker), ("Cuore", .heart), ("Caleidoscopio", .kaleido)]),
        ("Digitali", [("Glitch", .glitch), ("Colori separati", .rgbShift), ("Pixel", .pixelate)]),
        ("Materia", [("Fuoco", .burn), ("Inchiostro", .ink), ("Goccia", .ripple), ("Luce filtrante", .lightLeak)]),
        ("Originali", [("Fusione di luce", .lumaMelt), ("Liquido", .liquid), ("Scambio di colori", .colorSwap)]),
    ]

    public var title: String {
        Self.groups.lazy.flatMap(\.items).first { $0.kind == self }?.title ?? rawValue
    }
}

extension Project {
    /// Fa pulsare un effetto sui battiti della musica: scatta sul colpo e si spegne prima del successivo.
    /// Scrive normali keyframe, quindi ogni colpo si può ritoccare o togliere.
    public mutating func pulse(_ kind: Effect.Kind, on id: Clip.ID, beats: [MediaTime], every: Int, amount: Double) throws {
        guard every > 0, amount > 0 else { return }
        let chosen = beats.enumerated().filter { $0.offset % every == 0 }.map(\.element)
        guard chosen.count > 1 else { throw EditError.noAudio }
        try update(id) { clip in
            var keys: [Keyframe<Double>] = []
            for (i, beat) in chosen.enumerated() where clip.span.contains(beat) {
                let next = i + 1 < chosen.count ? chosen[i + 1] : beat + MediaTime(seconds: 0.5)
                let local = beat - clip.start, rise = MediaTime(seconds: 0.03)
                let fall = min((next - beat).scaled(by: 0.7), .init(seconds: 0.45))
                if local >= rise { keys.append(.init(time: local - rise, value: 0, easing: .linear)) }
                keys.append(.init(time: local, value: amount, easing: .bezier(x1: 0, y1: 0, x2: 0.58, y2: 1)))
                keys.append(.init(time: local + fall, value: 0, easing: .linear))
            }
            clip.editEffect(kind) { $0.parameters["amount"] = Animatable(0, keyframes: keys) }
        }
    }

    /// Battiti di tutte le musiche del progetto, in tempo timeline.
    public var allBeats: [MediaTime] {
        tracks.filter { !$0.isMuted }.flatMap(\.clips).flatMap { beats(of: $0.id) }.sorted()
    }
}
