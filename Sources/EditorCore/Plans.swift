import Foundation

/// Ciò che distingue la versione Pro dalla base. Tutto il resto è gratuito.
public enum ProFeature: String, CaseIterable, Hashable, Sendable {
    case layers, speed, smooth, textStyles, effects, transitions, color, masks, blend, retouch, steady
    case models, scenes, stickers, sound, karaoke, pitch, voices, longSubtitles, script, highlights, tracking, rhythm, versions
    case ultraHD, proRes, bitrate, audioFormats

    public var title: String {
        switch self {
        case .layers: "Più di due livelli video"
        case .speed: "Velocità variabile"
        case .smooth: "Rallentatore fluido"
        case .textStyles: "Caratteri, stili e animazioni di testo Pro"
        case .effects: "Tutti gli effetti"
        case .transitions: "Tutte le transizioni"
        case .color: "Filtri, ruote, curve e LUT"
        case .masks: "Maschere e rimozione dello sfondo"
        case .blend: "Metodi di fusione"
        case .retouch: "Ritocco e aumento della risoluzione"
        case .steady: "Stabilizzazione"
        case .models: "Tutti i modelli"
        case .scenes: "Scene animate"
        case .stickers: "Sticker personalizzati"
        case .sound: "Equalizzatore ed effetti voce"
        case .karaoke: "Karaoke"
        case .pitch: "Analisi dell'intonazione"
        case .voices: "Lettura del testo"
        case .longSubtitles: "Sottotitoli oltre un minuto"
        case .script: "Montaggio dalla trascrizione"
        case .highlights: "Clip brevi automatiche"
        case .tracking: "Inseguimento del soggetto e accessori sui volti"
        case .rhythm: "Montaggio a tempo di musica"
        case .versions: "Versioni con nome"
        case .ultraHD: "Esportazione in 4K"
        case .proRes: "Esportazione in ProRes"
        case .bitrate: "Bitrate elevato"
        case .audioFormats: "Audio senza perdita e solo audio"
        }
    }
}

/// Dotazione della versione base.
public enum BasePlan {
    public static let videoLayers = 2
    public static let subtitleSeconds = 60.0
    public static let videoMbps = 20.0
    public static let effects: Set<Effect.Kind> = [.blur, .sharpen, .vignette, .grain, .zoom, .pixelate]
    public static let transitions: Set<Transition.Kind> = [.dissolve, .fadeBlack, .flash, .wipe, .slide, .slideRight, .slideUp, .zoomBlur]
    public static let fonts: Set<String> = ["BebasNeue-Regular", "Anton-Regular", "Montserrat-ExtraBold", "PlayfairDisplay-Bold", "Caveat-Bold", "Bangers-Regular"]
    public static let animations: Set<TextStyle.Animation> = [.none, .fade, .pop, .slideUp, .typewriter]
}

extension TextStyle {
    public var needsPro: Bool {
        !BasePlan.animations.contains(animation) || gradient != nil || (glow ?? 0) > 0 || (depth ?? 0) > 0
            || (font.map { !BasePlan.fonts.contains($0) } ?? false) || isHollow == true || marker != nil || (spacing ?? 0) != 0
    }
}

extension Effect {
    var proFeature: ProFeature? {
        if BasePlan.effects.contains(kind) { return nil }
        switch kind {
        case .colorGrade:
            // Esposizione, contrasto, saturazione e temperatura sono nella base; le ruote no.
            let usesWheels = parameters.contains { key, value in
                let neutral: Double
                if key.hasPrefix("lift.") { neutral = 0 } else if key.hasPrefix("gamma.") || key.hasPrefix("gain.") { neutral = 1 } else { return false }
                return value != Animatable(neutral)
            }
            return usesWheels ? .color : nil
        case .hsl, .curves, .lut, .look: return .color
        case .mask, .removeBackground, .chromaKey: return .masks
        case .retouch: return .retouch
        default: return .effects
        }
    }
}

extension Project {
    /// Funzioni Pro presenti nel montaggio. Un progetto che ne contiene si apre e si modifica
    /// sempre: la versione Pro serve per aggiungerne di nuove e per esportare.
    public var proFeatures: Set<ProFeature> {
        var found: Set<ProFeature> = []
        var layers = 0, subtitles = 0.0
        for track in tracks where !track.clips.isEmpty {
            // I piani di una scena animata contano come una funzione sola, non come livelli in più.
            let onlyScenes = track.clips.allSatisfy { $0.isScene == true }
            if track.kind == .overlay || track.kind == .adjustment, !onlyScenes { layers += 1 }
            for clip in track.clips {
                if clip.isScene == true { found.insert(.scenes) }
                found.formUnion(clip.effects.compactMap(\.proFeature))
                if !clip.speed.isConstant { found.insert(.speed) }
                if clip.blend ?? .normal != .normal { found.insert(.blend) }
                if let transition = clip.transitionIn, !BasePlan.transitions.contains(transition.kind) { found.insert(.transitions) }
                if case .sticker(let name) = clip.content, FaceProp(name: name) != nil { found.insert(.tracking) }
                if case .text(let text) = clip.content {
                    if text.isSubtitle == true { subtitles += clip.duration.seconds }
                    if text.pitch != nil { found.insert(.pitch) }
                    if let style = text.style {
                        if style.fillsWords == true { found.insert(.karaoke) }
                        if style.needsPro { found.insert(.textStyles) }
                    }
                }
                guard let reference = clip.media else { continue }
                if track.kind == .sticker { found.insert(.stickers) }
                if reference.smooth != nil { found.insert(.smooth) }
                if reference.enhanced != nil { found.insert(.retouch) }
                if reference.steady != nil { found.insert(.steady) }
                if let asset = media[reference.assetID] {
                    if asset.speech != nil { found.insert(.voices) }
                    if asset.sound?.voiceLevel != nil { found.insert(.karaoke) }
                    if asset.voiceEffect != nil || asset.sound?.effect != nil || asset.sound?.equalizer.contains(where: { $0.magnitude >= 0.05 }) == true {
                        found.insert(.sound)
                    }
                }
            }
        }
        if layers > BasePlan.videoLayers { found.insert(.layers) }
        if subtitles > BasePlan.subtitleSeconds { found.insert(.longSubtitles) }
        // Ciò che arriva da un modello è già compreso; se il modello è Pro conta come una funzione sola.
        found.subtract((included ?? []).compactMap(ProFeature.init(rawValue:)))
        if isProModel == true { found.insert(.models) }
        return found
    }

    // MARK: Firma

    public static let signature = "Fatto con Ediph"

    /// La scelta di chi monta vale sempre; senza una scelta la firma c'è solo nella versione base.
    public func showsSignature(isPro: Bool) -> Bool { watermark ?? !isPro }

    /// Copia con la firma, da usare solo per esportare: nel progetto non resta traccia.
    public func signed() -> Project {
        guard duration > .zero else { return self }
        let width = Double(canvas.width), height = Double(canvas.height)
        let body = 0.036 * min(width, height)
        var style = TextStyle()
        style.size = body / width
        style.weight = .semibold
        style.design = .rounded
        // Mezza scritta (15 caratteri larghi in media poco più di metà corpo) più il margine.
        let side = 0.5 - (body * 4.4 + body) / width
        // Nei verticali in alto a sinistra: in basso le app sociali mettono i loro comandi.
        let isTall = height > width
        let position = isTall ? Vec2(-side, -0.5 + 0.08) : Vec2(side, 0.5 - body * 1.6 / height)
        let clip = Clip(content: .text(.init(string: Self.signature, style: style)), start: .zero, duration: duration,
                        transform: .init(position: .init(position)), opacity: .init(0.8))
        var copy = self
        copy.tracks.append(Track(kind: .text, clips: [clip]))
        return copy
    }
}
