import Foundation

// MARK: - Progetto

public struct Project: Identifiable, Hashable, Codable, Sendable {
    public static let currentSchema = 1

    public var schemaVersion = Project.currentSchema
    public var id: UUID
    public var name: String
    public var canvas: Canvas
    /// File importati. Le clip li citano per ID: lo stesso file può comparire molte volte.
    public var media: [UUID: MediaAsset]
    /// Dal basso verso l'alto: l'indice 0 è la traccia principale.
    public var tracks: [Track]
    /// Dove si era fermato il lavoro, per riprenderlo dallo stesso punto.
    public var playhead: MediaTime?
    /// Firma nel video esportato: nil finché chi monta non sceglie.
    public var watermark: Bool?
    /// Modello da cui è nato e funzioni Pro che il modello porta con sé.
    public var modelID: String?
    public var included: [String]?
    public var isProModel: Bool?

    public init(id: UUID = UUID(), name: String, canvas: Canvas = .vertical1080,
                media: [UUID: MediaAsset] = [:], tracks: [Track] = [Track(kind: .main)]) {
        self.id = id
        self.name = name
        self.canvas = canvas
        self.media = media
        self.tracks = tracks
    }

    public var duration: MediaTime {
        tracks.flatMap(\.clips).map(\.span.end).max() ?? .zero
    }
}

public struct Canvas: Hashable, Codable, Sendable {
    public enum ColorMode: String, Codable, Sendable { case sdrRec709, hdrHLG }

    public var width: Int
    public var height: Int
    public var frameRate: FrameRate
    public var colorMode: ColorMode

    public init(width: Int, height: Int, frameRate: FrameRate, colorMode: ColorMode = .sdrRec709) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.colorMode = colorMode
    }
    public static let vertical1080 = Canvas(width: 1080, height: 1920, frameRate: .fps30)
}

public struct MediaAsset: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case video, audio, image }

    public var id: UUID
    public var kind: Kind
    public var name: String
    /// Relativo alla cartella del progetto: il contenitore dell'app cambia percorso
    /// a ogni aggiornamento, quindi un percorso assoluto si romperebbe.
    public var relativePath: String
    public var duration: MediaTime
    public var hasAudio: Bool
    /// Battiti rilevati, nel tempo del file. Diventano punti di aggancio in timeline.
    public var beats: [MediaTime]?
    /// Per l'audio elaborato: file di partenza ed effetto, così si può cambiare o tornare indietro.
    public var originalID: UUID?
    public var voiceEffect: VoiceEffect?       // progetti precedenti: ora vale `sound`
    public var sound: SoundRecipe?
    /// Solo per le voci sintetiche: testo letto e impostazioni.
    public var speech: Speech?
    /// Copia a bassa risoluzione, usata solo dall'anteprima. L'export legge sempre l'originale.
    public var proxyPath: String?

    public init(id: UUID = UUID(), kind: Kind, name: String, relativePath: String,
                duration: MediaTime, hasAudio: Bool) {
        self.id = id
        self.kind = kind
        self.name = name
        self.relativePath = relativePath
        self.duration = duration
        self.hasAudio = hasAudio
    }
}

/// Trattamenti della voce. L'elaborazione crea un nuovo file: l'originale non si tocca.
public enum VoiceEffect: String, Codable, Sendable, CaseIterable {
    case clean, telephone, hall, high, deep, robot
}

// MARK: - Tracce e clip

public struct Track: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case main, overlay, text, sticker, adjustment, audio }

    public var id: UUID
    public var kind: Kind
    public var clips: [Clip]     // sempre ordinate per `start`
    public var isMuted: Bool
    public var isHidden: Bool
    public var isLocked: Bool

    public init(id: UUID = UUID(), kind: Kind, clips: [Clip] = [],
                isMuted: Bool = false, isHidden: Bool = false, isLocked: Bool = false) {
        self.id = id
        self.kind = kind
        self.clips = clips
        self.isMuted = isMuted
        self.isHidden = isHidden
        self.isLocked = isLocked
    }

    /// La traccia principale non ha buchi: le clip si agganciano l'una all'altra.
    public var isMagnetic: Bool { kind == .main }
}

public struct Clip: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var content: ClipContent
    public var start: MediaTime
    public var duration: MediaTime
    public var speed: SpeedCurve

    public var transform: ClipTransform
    public var opacity: Animatable<Double>
    public var volume: Animatable<Double>
    public var effects: [Effect]
    /// Transizione dalla clip precedente. La sua durata è la sovrapposizione tra le due.
    public var transitionIn: Transition?
    /// Clip con lo stesso valore si spostano insieme (video e audio separato).
    public var linkID: UUID?
    // I campi aggiunti dopo la prima versione sono opzionali: i vecchi progetti si riaprono.
    public var fadeIn: MediaTime?
    /// Clip nata da una scena animata (vedi `AnimatedScene`).
    public var isScene: Bool?
    public var fadeOut: MediaTime?
    /// Come il livello si mescola con ciò che sta sotto; nil = normale.
    public var blend: BlendMode?

    public init(id: UUID = UUID(), content: ClipContent, start: MediaTime = .zero, duration: MediaTime,
                speed: SpeedCurve = .normal, transform: ClipTransform = .init(),
                opacity: Animatable<Double> = .init(1), volume: Animatable<Double> = .init(1),
                effects: [Effect] = [], transitionIn: Transition? = nil, linkID: UUID? = nil) {
        self.id = id
        self.content = content
        self.start = start
        self.duration = duration
        self.speed = speed
        self.transform = transform
        self.opacity = opacity
        self.volume = volume
        self.effects = effects
        self.transitionIn = transitionIn
        self.linkID = linkID
    }

    public var span: TimeSpan { .init(start: start, duration: duration) }

    public var media: MediaReference? {
        if case .media(let reference) = content { return reference }
        return nil
    }
}

public enum ClipContent: Hashable, Codable, Sendable {
    case media(MediaReference)
    case text(TextContent)
    case sticker(name: String)
    /// Livello di regolazione: i suoi effetti valgono per tutto ciò che sta sotto.
    case adjustment
}

/// Un tratto del video sorgente riscritto con fotogrammi intermedi. I tempi restano quelli del
/// file originale: tagli e audio non cambiano, e basta toglierlo per tornare indietro.
public struct SmoothVideo: Hashable, Codable, Sendable {
    public var relativePath: String
    /// Tratto coperto, nel tempo del file originale.
    public var span: TimeSpan
    public init(relativePath: String, span: TimeSpan) {
        self.relativePath = relativePath
        self.span = span
    }
}

public struct MediaReference: Hashable, Codable, Sendable {
    public var assetID: UUID
    public var sourceRange: TimeSpan
    /// Vero quando l'audio è stato separato in una clip propria (taglio a J o a L).
    public var audioDetached: Bool
    /// Versione con fotogrammi generati, per il rallentatore fluido.
    public var smooth: SmoothVideo?
    /// Versione a risoluzione aumentata.
    public var enhanced: SmoothVideo?
    /// Correzione del mosso, legata al file: sopravvive a tagli e cambi di velocità.
    public var steady: Stabilization?

    public init(assetID: UUID, sourceRange: TimeSpan, audioDetached: Bool = false) {
        self.assetID = assetID
        self.sourceRange = sourceRange
        self.audioDetached = audioDetached
    }
}

public struct TextContent: Hashable, Codable, Sendable {
    public struct Word: Hashable, Codable, Sendable {
        public var text: String
        public var span: TimeSpan    // relativo alla clip: serve ai sottotitoli animati
        public init(text: String, span: TimeSpan) { self.text = text; self.span = span }
    }
    public var string: String
    public var styleID: String
    public var words: [Word]
    public var style: TextStyle?
    /// Se presente, al posto del testo si legge la nota cantata.
    public var pitch: PitchOverlay?
    /// Creato dai sottotitoli automatici: serve a rigenerarli senza toccare gli altri testi.
    public var isSubtitle: Bool?
    public init(string: String, styleID: String = "default", words: [Word] = [],
                style: TextStyle? = nil, isSubtitle: Bool? = nil) {
        self.style = style
        self.isSubtitle = isSubtitle
        self.string = string
        self.styleID = styleID
        self.words = words
    }
}

/// Posizione in frazioni del canvas: cambiare formato o risoluzione non sposta nulla.
public struct ClipTransform: Hashable, Codable, Sendable {
    public var position: Animatable<Vec2>     // (0,0) = centro
    public var scale: Animatable<Double>      // 1 = adattata al canvas
    public var rotation: Animatable<Double>   // radianti, senso orario

    public init(position: Animatable<Vec2> = .init(.zero), scale: Animatable<Double> = .init(1),
                rotation: Animatable<Double> = .init(0)) {
        self.position = position
        self.scale = scale
        self.rotation = rotation
    }
}

// MARK: - Effetti e transizioni

/// Un effetto è un identificatore più parametri animabili. Aggiungerne uno non richiede
/// di cambiare lo schema, e un progetto con effetti sconosciuti si riapre senza perderli.
public struct Effect: Identifiable, Hashable, Codable, Sendable {
    public struct Kind: RawRepresentable, Hashable, Codable, Sendable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        public static let colorGrade = Kind(rawValue: "color.grade")
        public static let hsl = Kind(rawValue: "color.hsl")
        public static let curves = Kind(rawValue: "color.curves")
        public static let lut = Kind(rawValue: "color.lut")
        public static let blur = Kind(rawValue: "fx.blur")
        public static let sharpen = Kind(rawValue: "fx.sharpen")
        public static let vignette = Kind(rawValue: "fx.vignette")
        public static let grain = Kind(rawValue: "fx.grain")
        public static let rgbSplit = Kind(rawValue: "fx.rgbSplit")
        public static let pixelate = Kind(rawValue: "fx.pixelate")
        public static let mask = Kind(rawValue: "mask.shape")
        public static let removeBackground = Kind(rawValue: "background.remove")
    }

    public var id: UUID
    public var kind: Kind
    public var isEnabled: Bool
    public var parameters: [String: Animatable<Double>]
    /// File collegato (una LUT), relativo alla cartella del progetto.
    public var resource: String?
    /// Punti delle curve tonali, per canale.
    public var curves: [String: [Vec2]]?

    public init(id: UUID = UUID(), kind: Kind, isEnabled: Bool = true,
                parameters: [String: Animatable<Double>] = [:]) {
        self.id = id
        self.kind = kind
        self.isEnabled = isEnabled
        self.parameters = parameters
    }
}

/// L'ordine è il numero che riceve lo shader: i casi nuovi vanno in fondo.
public enum BlendMode: String, Codable, Sendable, CaseIterable {
    case normal, multiply, screen, overlay, add, softLight, difference, darken, lighten, color, luminosity

    public var title: String {
        switch self {
        case .normal: "Normale"
        case .multiply: "Moltiplica"
        case .screen: "Schermo"
        case .overlay: "Sovrapponi"
        case .add: "Somma"
        case .softLight: "Luce soffusa"
        case .difference: "Differenza"
        case .darken: "Scurisci"
        case .lighten: "Schiarisci"
        case .color: "Colore"
        case .luminosity: "Luminosità"
        }
    }
}

public struct Transition: Hashable, Codable, Sendable {
    /// L'ordine è il numero che riceve lo shader: i casi nuovi vanno sempre in fondo.
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case dissolve, zoomBlur, glitch, slide, slideRight, slideUp, slideDown, wipe, diagonal, clock, iris, blinds
        case checker, fadeBlack, flash, whip, spin, cube, flip, ripple, pixelate, burn, ink, lightLeak
        case rgbShift, defocus, lumaMelt, doors, kaleido, liquid, filmRoll, shake, heart, stretch, strips, colorSwap
    }
    public var kind: Kind
    public var duration: MediaTime
    public init(kind: Kind, duration: MediaTime) { self.kind = kind; self.duration = duration }
}
