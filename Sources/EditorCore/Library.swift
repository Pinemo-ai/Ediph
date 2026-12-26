import Foundation

/// Ciò che riguarda i progetti ma non il montaggio: cartelle, cestino, esportazioni.
/// Sta in un file a parte, quindi i progetti restano leggibili anche se questo si perde.
public struct LibraryIndex: Codable, Hashable, Sendable {
    public static let trashDays = 30.0

    public var folders: [String] = []
    /// Cartella di ogni progetto.
    public var placement: [UUID: String] = [:]
    public var trashed: [UUID: Date] = [:]
    public var exported: Set<UUID> = []
    public init() {}

    public mutating func addFolder(_ name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 40, !folders.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) else { return false }
        folders.append(clean)
        folders.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return true
    }
    /// Togliere una cartella non tocca i progetti che contiene.
    public mutating func removeFolder(_ name: String) {
        folders.removeAll { $0 == name }
        placement = placement.filter { $0.value != name }
    }
    public mutating func move(_ id: UUID, to folder: String?) { placement[id] = folder.flatMap { folders.contains($0) ? $0 : nil } }
    public func daysLeft(_ id: UUID, now: Date = .now) -> Int? {
        trashed[id].map { max(0, Int((Self.trashDays - now.timeIntervalSince($0) / 86_400).rounded(.up))) }
    }
    /// Progetti rimasti nel cestino oltre il termine.
    public func expired(now: Date = .now) -> [UUID] { trashed.filter { now.timeIntervalSince($0.value) >= Self.trashDays * 86_400 }.map(\.key) }
    public mutating func forget(_ id: UUID) {
        placement[id] = nil
        trashed[id] = nil
        exported.remove(id)
    }
}

/// Taccuino: un'idea con la lista delle riprese da fare.
public struct Idea: Identifiable, Codable, Hashable, Sendable {
    public struct Shot: Identifiable, Codable, Hashable, Sendable {
        public var id = UUID()
        public var text: String
        public var seconds: Double
        public var isDone = false
        public init(_ text: String, seconds: Double = 3) { self.text = text; self.seconds = seconds }
    }
    public var id = UUID()
    public var title: String
    public var note: String
    public var shots: [Shot]
    public var modified: Date
    /// Montaggio nato da questa idea.
    public var projectID: UUID?
    public init(title: String = "", note: String = "", shots: [Shot] = [], modified: Date = .now) {
        self.title = title; self.note = note; self.shots = shots; self.modified = modified
    }

    public var done: Int { shots.filter(\.isDone).count }
    public var seconds: Double { shots.reduce(0) { $0 + $1.seconds } }

    /// Montaggio pronto da riempire: un titolo per ripresa, con la durata prevista. Le riprese si
    /// importano nell'ordine della lista e i promemoria si cancellano quando non servono più.
    public func project(canvas: Canvas = .vertical1080) -> Project {
        var p = Project(name: title.isEmpty ? "Idea" : title, canvas: canvas)
        var at = MediaTime.zero
        for shot in shots where shot.seconds > 0 {
            var style = TextStyle()
            style.size = 0.055
            style.weight = .semibold
            style.background = RGBA(0, 0, 0, 0.6)
            style.hasShadow = false
            var clip = Clip(content: .text(.init(string: shot.text, style: style)), start: at, duration: .init(seconds: shot.seconds))
            clip.transform.position = .init(Vec2(0, 0.36))
            p.place(clip, onKind: .text)
            at = at + .init(seconds: shot.seconds)
        }
        return p
    }
}

/// Un file JSON che si legge all'avvio e si riscrive per intero: basta per elenchi piccoli.
public enum SmallFile {
    public static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    public static func save<T: Encodable>(_ value: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

/// Un tratto della miniatura delle tracce: riconosce un progetto a colpo d'occhio.
public struct TrackPrint: Hashable, Sendable {
    public enum Row: Int, Hashable, Sendable { case over, main, audio }
    public var row: Row
    public var start, end: Double       // 0...1
}

extension Project {
    public var trackPrint: [TrackPrint] {
        let total = duration.seconds
        guard total > 0 else { return [] }
        var result: [TrackPrint] = []
        for row in [TrackPrint.Row.over, .main, .audio] {
            let clips = tracks.filter { t in
                switch row {
                case .main: t.kind == .main
                case .audio: t.kind == .audio
                case .over: t.kind != .main && t.kind != .audio
                }
            }.flatMap(\.clips).sorted { $0.start < $1.start }
            var last: TrackPrint?
            for clip in clips {
                let a = clip.start.seconds / total, b = clip.span.end.seconds / total
                // Sopra e sotto si uniscono i tratti che si toccano; nel video ogni taglio resta visibile.
                if row != .main, var previous = last, a <= previous.end + 0.004 {
                    previous.end = max(previous.end, b)
                    last = previous
                    result[result.count - 1] = previous
                } else {
                    let new = TrackPrint(row: row, start: a, end: b)
                    result.append(new)
                    last = new
                }
            }
        }
        return result
    }
}

/// Schemi colore dell'app. L'editor resta scuro in tutti: cambia solo l'accento.
public enum Scheme: String, CaseIterable, Codable, Hashable, Sendable {
    case mint, cyan, violet, mono, day, sky

    public var title: String {
        switch self {
        case .mint: "Menta"
        case .cyan: "Ciano"
        case .violet: "Viola"
        case .mono: "Mono"
        case .day: "Giorno"
        case .sky: "Cielo"
        }
    }
    public var isLight: Bool { self == .day || self == .sky }

    public struct Colors: Hashable, Sendable {
        /// Fondo, pannelli, schede in rilievo, testo, testo secondario, accento, testo sull'accento, accento nell'editor.
        public var ground, surface, raised, text, muted, accent, onAccent, editorAccent: RGBA
    }
    private static func hex(_ v: Int) -> RGBA { RGBA(Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255) }
    public var colors: Colors {
        func make(_ v: [Int]) -> Colors {
            let c = v.map(Self.hex)
            return .init(ground: c[0], surface: c[1], raised: c[2], text: c[3], muted: c[4], accent: c[5], onAccent: c[6], editorAccent: c[7])
        }
        return switch self {
        case .mint: make([0x0D0D0F, 0x16161A, 0x202026, 0xF5F6F8, 0x9C9EA8, 0x00E599, 0x00170F, 0x00E599])
        case .cyan: make([0x0B0D10, 0x14181D, 0x1D2329, 0xF3F7FA, 0x96A0AB, 0x00E5FF, 0x00161A, 0x00E5FF])
        case .violet: make([0x0E0C14, 0x181522, 0x231F30, 0xF6F4FB, 0xA29DB2, 0xA58BFF, 0x120A2B, 0xA58BFF])
        case .mono: make([0x000000, 0x111113, 0x1C1C1F, 0xFFFFFF, 0x9B9BA1, 0xFFFFFF, 0x000000, 0xFFFFFF])
        case .day: make([0xF6F6F8, 0xFFFFFF, 0xECECF0, 0x111114, 0x5E606A, 0x007A52, 0xFFFFFF, 0x00E599])
        case .sky: make([0xF1F5FA, 0xFFFFFF, 0xE4EBF4, 0x0E1420, 0x566072, 0x1258D6, 0xFFFFFF, 0x4DA3FF])
        }
    }

    /// Rapporto di contrasto tra due colori, da 1 a 21.
    public static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        func luminance(_ c: RGBA) -> Double {
            let v = [c.r, c.g, c.b].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

/// Scelta dell'aspetto. All'inizio segue l'iPhone, come consiglia Apple.
public struct Appearance: Codable, Hashable, Sendable {
    public enum Mode: String, CaseIterable, Codable, Hashable, Sendable { case system, dark, light }
    public var mode = Mode.system
    public var dark = Scheme.mint
    public var light = Scheme.day
    public init() {}

    public func scheme(systemIsDark: Bool) -> Scheme {
        switch mode {
        case .system: systemIsDark ? dark : light
        case .dark: dark
        case .light: light
        }
    }
    /// Toccare uno schema lo assegna al suo lato e, se serve, cambia modo perché si veda subito.
    public mutating func choose(_ scheme: Scheme, systemIsDark: Bool) {
        if scheme.isLight { light = scheme } else { dark = scheme }
        if self.scheme(systemIsDark: systemIsDark) != scheme { mode = scheme.isLight ? .light : .dark }
    }
}
