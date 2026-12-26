import Foundation

/// Un modello: la ricetta di un montaggio. Con le foto e i video scelti produce un progetto normale,
/// fatto di clip, testi e keyframe che si possono ritoccare uno per uno.
public struct EditModel: Identifiable, Hashable, Sendable {
    public enum Category: String, CaseIterable, Hashable, Sendable {
        case christmas = "Natale", newYear = "Capodanno", recap = "Il 2026", couple = "Coppia", family = "Famiglia"
        case travel = "Viaggi", style = "Stile", food = "Cucina", work = "Lavoro", music = "Musica e sport", winter = "Inverno"
    }
    public enum Layout: Hashable, Sendable {
        /// A tutto schermo.
        case full
        /// Una carta alla volta sul fondo.
        case card(Paper.Card, Paper.Ground)
        /// Le carte si accumulano, come in un album. Al massimo quattro insieme.
        case pile(Paper.Card, Paper.Ground)
        /// Griglia che si riempie: colonne e righe.
        case grid(Int, Int, Paper.Ground)
        /// Due metà: la clip e la successiva, una sopra l'altra.
        case split
    }
    public enum Move: Hashable, Sendable {
        case still, zoomIn, zoomOut, alternate, punch, pan, sway
        /// Parte lento, scatta, rallenta sul finale.
        case ramp
        /// Metà della clip al rallentatore.
        case slow
    }
    public struct Title: Hashable, Sendable {
        public var text: String
        /// Prima e ultima clip su cui resta. -1: fino alla fine.
        public var from: Int, to: Int
        public var style: String
        public var y: Double
        public var size: Double?
    }

    public var id: String
    public var name: String
    public var category: Category
    /// Cosa mettere, in una riga.
    public var hint: String
    public var bpm: Double
    public var groove: SoundMaker.Groove
    /// Durata di ogni clip, in battiti.
    public var beats: [Double]
    public var look: String?
    public var layout: Layout
    public var move: Move
    /// Transizioni, ripetute in ciclo; nil = taglio netto.
    public var cuts: [Transition.Kind?]
    public var effects: [Effect.Kind: Double]
    public var air: AirEffect?
    /// Clip su cui cadono le particelle; -1 = tutte.
    public var airFrom: Int
    public var titles: [Title]
    /// Una scritta per clip (mesi, luoghi, passaggi).
    public var captions: [String]
    public var captionStyle: String
    /// Suoni sull'attacco di una clip.
    public var sounds: [Int: SoundMaker.Effect]
    public var isFree: Bool

    init(_ id: String, _ name: String, _ category: Category, _ hint: String, bpm: Double, _ groove: SoundMaker.Groove, _ beats: String,
         look: String? = nil, _ layout: Layout = .full, _ move: Move = .still, cuts: [Transition.Kind?] = [nil],
         fx: [Effect.Kind: Double] = [:], air: AirEffect? = nil, airFrom: Int = 0, titles: [Title] = [],
         captions: String = "", captionStyle: String = "Semplice", sounds: [Int: SoundMaker.Effect] = [:], free: Bool = false) {
        self.id = id; self.name = name; self.category = category; self.hint = hint; self.bpm = bpm; self.groove = groove
        // "4x2 1x8": due clip da quattro battiti, otto da uno.
        self.beats = beats.split(separator: " ").flatMap { part -> [Double] in
            let p = part.split(separator: "x")
            return Array(repeating: Double(p[0]) ?? 1, count: p.count > 1 ? Int(p[1]) ?? 1 : 1)
        }
        self.look = look; self.layout = layout; self.move = move; self.cuts = cuts; effects = fx; self.air = air; self.airFrom = airFrom
        self.titles = titles; self.captions = captions.isEmpty ? [] : captions.components(separatedBy: "|"); self.captionStyle = captionStyle
        self.sounds = sounds; isFree = free
    }

    public var slots: Int { beats.count }
    public var seconds: Double { beats.reduce(0, +) * 60 / bpm }
    /// Tutte le scritte modificabili, nell'ordine in cui compaiono.
    public var texts: [String] { titles.map(\.text) + captions }

    public static func named(_ id: String) -> EditModel? { all.first { $0.id == id } }
}

public struct ModelMedia: Hashable, Sendable {
    public var asset: MediaAsset
    /// Larghezza divisa per altezza, con il video già raddrizzato.
    public var aspect: Double
    public init(_ asset: MediaAsset, aspect: Double) { self.asset = asset; self.aspect = aspect }
}

extension Project {
    /// Monta il modello con i contenuti scelti. Se sono meno delle clip richieste, ricominciano da capo.
    ///
    /// `music`: base già scritta su file; `effects`: file degli effetti sonori richiesti dal modello.
    public static func make(_ model: EditModel, name: String, media items: [ModelMedia], texts: [String]? = nil,
                            music: MediaAsset? = nil, effects: [SoundMaker.Effect: MediaAsset] = [:],
                            canvas: Canvas = .vertical1080) throws -> Project {
        guard !items.isEmpty else { throw EditError.incompatibleTrack }
        var p = Project(name: name, canvas: canvas)
        let beat = 60 / model.bpm, ratio = Double(canvas.width) / Double(canvas.height), n = model.slots
        let words = texts.map { given in model.texts.indices.map { $0 < given.count ? given[$0] : model.texts[$0] } } ?? model.texts
        let linear = Easing.linear, settle = Easing.bezier(x1: 0.16, y1: 1, x2: 0.3, y2: 1)
        func pick(_ i: Int) -> ModelMedia { items[i % items.count] }
        func cut(_ i: Int) -> Transition? {
            guard i > 0, i < n, let kind = model.cuts[(i - 1) % model.cuts.count] else { return nil }
            let shortest = min(model.beats[i - 1], model.beats[i]) * beat
            return Transition(kind: kind, duration: .init(seconds: min(0.45, shortest * 0.45)))
        }
        for item in items { p.media[item.asset.id] = item.asset }

        /// Aspetto comune a tutte le immagini del modello.
        func dress(_ clip: inout Clip) {
            if let look = model.look {
                clip.editEffect(.look) { $0.resource = look; $0.parameters["amount"] = .init(1) }
            }
            for (kind, amount) in model.effects { clip.editEffect(kind) { $0.parameters["amount"] = .init(amount) } }
        }

        // 1. Traccia principale: una clip per posto, a tempo. La transizione si sovrappone, quindi la
        //    clip prima si allunga di altrettanto e il taglio resta sul battito.
        var ids: [Clip.ID] = []
        for i in 0..<n {
            let item = pick(i), length: Double = model.beats[i] * beat + (cut(i + 1)?.duration.seconds ?? 0)
            var clip = Clip(content: .media(.init(assetID: item.asset.id, sourceRange: .init(start: .zero, duration: .init(seconds: length)))),
                            duration: .init(seconds: length))
            if item.asset.kind == .video {
                switch model.move {
                case .ramp: clip.speed = SpeedCurve(points: [.init(0, 0.6), .init(0.35, 0.6), .init(0.55, 2.6), .init(0.75, 1), .init(1, 0.7)])
                case .slow: clip.speed = .constant(0.5)
                default: break
                }
            }
            if model.layout == .full { clip.volume = .init(music == nil ? 1 : 0.35) } else { clip.volume = .init(0) }
            let fill = Reframe.fillScale(source: item.aspect, canvas: ratio)
            clip.transform = move(model.move, index: i, fill: fill, length: length, linear: linear, settle: settle)
            dress(&clip)
            clip.transitionIn = cut(i)
            ids.append(clip.id)
            p.appendToMain(clip)
            try p.replaceMedia(of: clip.id, with: item.asset)
        }
        func span(_ i: Int) -> TimeSpan { p.clip(ids[min(max(i, 0), n - 1)])?.span ?? .init(start: .zero, duration: .zero) }
        /// Istante del taglio: a metà della transizione.
        func hit(_ i: Int) -> MediaTime { i == 0 ? .zero : span(i).start }
        let end = span(n - 1).end

        // 2. Composizioni. Ogni livello ha la sua traccia: l'ordine è quello di sovrapposizione.
        func layer(_ clip: Clip, _ kind: Track.Kind) { p.tracks.append(Track(kind: kind, clips: [clip])) }
        func sticker(_ name: String, _ span: TimeSpan) -> Clip { Clip(content: .sticker(name: name), start: span.start, duration: span.duration) }
        /// Foto ritagliata in una finestra; `size` in frazioni della larghezza del canvas.
        func window(_ i: Int, _ span: TimeSpan, size: Vec2, center: Vec2, rotation: Double) -> Clip {
            let item = pick(i)
            var clip = Clip(content: .media(.init(assetID: item.asset.id, sourceRange: .init(start: .zero, duration: span.duration))),
                            start: span.start, duration: span.duration)
            clip.volume = .init(0)
            // Misura dell'immagine adattata al canvas, in larghezze di canvas.
            let w: Double = min(1, item.aspect / ratio), h: Double = w / item.aspect
            let k: Double = max(size.x / w, size.y / h)
            clip.transform = .init(position: .init(center), scale: .init(k), rotation: .init(rotation))
            clip.editEffect(.mask) { e in
                e.parameters = ["shape": .init(1), "x": .init(0.5), "y": .init(0.5), "feather": .init(0),
                                "w": .init(size.x / (w * k) / 2), "h": .init(size.y / (h * k) / 2)]
            }
            if item.asset.kind == .video, var m = clip.media {
                // Al centro del video; se è corto, il livello finisce prima.
                let used = min(clip.duration, item.asset.duration)
                m.sourceRange = .init(start: (item.asset.duration - used).scaled(by: 0.5), duration: used)
                clip.content = .media(m)
                clip.duration = used
            }
            dress(&clip)
            return clip
        }
        func enter(_ clip: inout Clip, from: Vec2, turn: Double) {
            let time = MediaTime(seconds: min(0.42, clip.duration.seconds * 0.4))
            let place = clip.transform.position.base, angle = clip.transform.rotation.base, scale = clip.transform.scale.base
            clip.transform.position = .init(place, keyframes: [.init(time: .zero, value: Vec2(place.x + from.x, place.y + from.y), easing: settle),
                                                              .init(time: time, value: place, easing: linear)])
            clip.transform.rotation = .init(angle, keyframes: [.init(time: .zero, value: angle + turn, easing: settle), .init(time: time, value: angle, easing: linear)])
            clip.transform.scale = .init(scale, keyframes: [.init(time: .zero, value: scale * 1.12, easing: settle), .init(time: time, value: scale, easing: linear)])
        }
        let tilt = [-0.055, 0.045, -0.025, 0.065, -0.04, 0.03]

        switch model.layout {
        case .full: break
        case .card(let card, let ground), .pile(let card, let ground):
            layer(sticker(Paper.ground(ground).name, .init(start: .zero, duration: end)), .sticker)
            var piles = false
            if case .pile = model.layout { piles = true }
            let size = piles ? Vec2(0.6, 0.72) : Vec2(0.76, 0.95)
            let spots = [Vec2(-0.09, -0.14), Vec2(0.1, 0.03), Vec2(-0.06, 0.14), Vec2(0.07, -0.08), Vec2(-0.1, 0.05), Vec2(0.08, 0.13)]
            for i in 0..<n {
                // Nell'album ogni carta resta sotto le tre successive, poi sparisce coperta.
                let last = piles ? hit(min(i + 4, n)) : hit(i + 1)
                // Una alla volta: la precedente resta sotto finché la nuova non è arrivata.
                let linger = MediaTime(seconds: piles ? 0 : 0.42)
                let time = TimeSpan(from: hit(i), to: i + (piles ? 4 : 1) >= n ? end : min(last + linger, end))
                let center = piles ? spots[i % spots.count] : Vec2(0, -0.03), angle = piles ? tilt[i % tilt.count] : tilt[i % tilt.count] * 0.4
                let border = Paper.border(card), side = i % 2 == 0 ? -1.0 : 1.0
                var paper = sticker(Paper.card(card, width: size.x, height: size.y).name, time)
                // Il bordo basso è più alto: il centro della carta scende, ruotando con lei.
                let drop: Double = (border.bottom - border.top) * size.x / 2
                paper.transform = .init(position: .init(Vec2(center.x - sin(angle) * drop, center.y + cos(angle) * drop * ratio)), rotation: .init(angle))
                var photo = window(i, time, size: size, center: center, rotation: angle)
                let from = piles ? Vec2(side * 0.9, 0.1) : Vec2(0, 0.9)
                enter(&paper, from: from, turn: side * 0.2)
                enter(&photo, from: from, turn: side * 0.2)
                paper.linkID = UUID()
                photo.linkID = paper.linkID
                layer(paper, .sticker)
                layer(photo, .overlay)
            }
        case .grid(let columns, let rows, let ground):
            let cells = columns * rows, gap = 0.018, height: Double = 1 / ratio
            // Le clip che non riempiono un'altra griglia intera chiudono a tutto schermo.
            let full = max(cells, n / cells * cells), over = min(full, n)
            let closing = over < n ? hit(over) : end
            layer(sticker(Paper.ground(ground).name, .init(from: .zero, to: closing)), .sticker)
            let cell = Vec2((1 - gap * Double(columns + 1)) / Double(columns), (height - gap * Double(rows + 1)) / Double(rows))
            for i in 0..<over {
                let page = i / cells, k = i % cells, close = (page + 1) * cells
                let time = TimeSpan(from: hit(i), to: close >= over ? closing : hit(close))
                let x: Double = gap + cell.x / 2 + Double(k % columns) * (cell.x + gap) - 0.5
                let y: Double = (gap + cell.y / 2 + Double(k / columns) * (cell.y + gap)) / height - 0.5
                var photo = window(i, time, size: cell, center: Vec2(x, y), rotation: 0)
                enter(&photo, from: .zero, turn: 0)
                layer(photo, .overlay)
            }
        case .split:
            // Sopra la clip, sotto la successiva: per i confronti.
            let height: Double = 1 / ratio, size = Vec2(1, height / 2 - 0.004)
            for i in stride(from: 0, to: n, by: 2) where i + 1 < n {
                // Prima la clip da sola a tutto schermo; poi sale e lascia posto al confronto.
                let close = i + 2 >= n ? end : hit(i + 2)
                layer(sticker(Paper.ground(.white).name, .init(from: hit(i + 1), to: close)), .sticker)
                var top = window(i, .init(from: hit(i + 1), to: close), size: size, center: Vec2(0, -0.25), rotation: 0)
                enter(&top, from: Vec2(0, 0.25), turn: 0)
                layer(top, .overlay)
                var bottom = window(i + 1, .init(from: hit(i + 1), to: close), size: size, center: Vec2(0, 0.25), rotation: 0)
                enter(&bottom, from: Vec2(0, 0.5), turn: 0)
                layer(bottom, .overlay)
            }
        }

        // 3. Particelle, scritte e suoni.
        if let air = model.air {
            let start = hit(model.airFrom)
            var clip = sticker(air.name, .init(from: start, to: end))
            if model.airFrom > 0 { clip.opacity = .init(0, keyframes: [.init(time: .zero, value: 0, easing: linear), .init(time: .init(seconds: 0.25), value: 1, easing: linear)]) }
            layer(clip, .sticker)
        }
        let onPaper: Bool = switch model.layout {
        case .card(_, let g), .pile(_, let g), .grid(_, _, let g): !g.isDark
        default: false
        }
        func write(_ text: String, style name: String, from: MediaTime, to: MediaTime, y: Double, size: Double?) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, to > from else { return }
            var style = EditModel.style(name)
            if let size { style.size = size }
            // Sul fondo chiaro il bianco non si legge.
            var onPaper = onPaper
            if case .grid(let columns, let rows, _) = model.layout { onPaper = onPaper && from < hit(max(columns * rows, n / (columns * rows) * columns * rows)) }
            if onPaper, style.color == .white, style.background.a == 0, style.isHollow != true { style.color = RGBA(0.12, 0.11, 0.1); style.hasShadow = false }
            // Parole lunghe: il corpo scende finché la riga sta nel canvas.
            let longest = text.split(separator: "\n").flatMap { $0.split(separator: " ") }.map(\.count).max() ?? 1
            let room: Double = 0.84 / (Double(max(longest, 1)) * (0.58 + (style.spacing ?? 0)))
            style.size = min(style.size, room)
            var clip = Clip(content: .text(.init(string: text, style: style)), start: from, duration: to - from)
            clip.transform.position = .init(Vec2(0, y))
            p.place(clip, onKind: .text)
        }
        for (k, title) in model.titles.enumerated() {
            write(words[k], style: title.style, from: hit(title.from), to: title.to < 0 || title.to >= n - 1 ? end : hit(title.to + 1), y: title.y, size: title.size)
        }
        for (i, _) in model.captions.enumerated() where i < n {
            let y: Double = switch model.layout {
            case .card, .pile: 0.36
            case .split: i % 2 == 0 ? -0.06 : 0.42
            default: 0.3
            }
            write(words[model.titles.count + i], style: model.captionStyle, from: hit(i), to: model.layout == .split && i % 2 == 0 && i + 2 < n ? hit(i + 2) : i + 1 >= n || model.layout == .split && i + 2 >= n ? end : hit(i + 1), y: y, size: nil)
        }
        if let music {
            p.media[music.id] = music
            let length = min(end, music.duration)
            var clip = Clip(content: .media(.init(assetID: music.id, sourceRange: .init(start: .zero, duration: length))), duration: length)
            clip.fadeOut = .init(seconds: min(0.8, length.seconds / 4))
            p.tracks.append(Track(kind: .audio, clips: [clip]))
        }
        for (i, sound) in model.sounds.sorted(by: { $0.key < $1.key }) where i < n {
            guard let asset = effects[sound] else { continue }
            p.media[asset.id] = asset
            let start = hit(i), length = min(asset.duration, end - start)
            guard length > .zero else { continue }
            p.tracks.append(Track(kind: .audio, clips: [Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: length))), start: start, duration: length)]))
        }
        // 4. Ciò che il modello contiene conta come una funzione sola.
        p.modelID = model.id
        p.included = p.proFeatures.map(\.rawValue).sorted()
        p.isProModel = model.isFree ? nil : true
        return p
    }

    private static func move(_ move: EditModel.Move, index i: Int, fill: Double, length: Double, linear: Easing, settle: Easing) -> ClipTransform {
        let end = MediaTime(seconds: length)
        func scale(_ a: Double, _ b: Double) -> Animatable<Double> {
            .init(fill * a, keyframes: [.init(time: .zero, value: fill * a, easing: linear), .init(time: end, value: fill * b, easing: linear)])
        }
        switch move {
        case .still, .ramp, .slow: return .init(scale: .init(fill))
        case .zoomIn: return .init(scale: scale(1, 1.12))
        case .zoomOut: return .init(scale: scale(1.12, 1))
        case .alternate: return .init(scale: i % 2 == 0 ? scale(1, 1.12) : scale(1.12, 1))
        case .punch:
            return .init(scale: .init(fill, keyframes: [.init(time: .zero, value: fill * 1.22, easing: settle),
                                                        .init(time: .init(seconds: min(0.3, length * 0.7)), value: fill, easing: linear)]))
        case .pan:
            let side: Double = i % 2 == 0 ? 0.05 : -0.05
            return .init(position: .init(Vec2(-side, 0), keyframes: [.init(time: .zero, value: Vec2(-side, 0), easing: linear), .init(time: end, value: Vec2(side, 0), easing: linear)]),
                         scale: .init(fill * 1.12))
        case .sway:
            let side: Double = i % 2 == 0 ? 0.022 : -0.022
            return .init(scale: .init(fill * 1.12), rotation: .init(-side, keyframes: [.init(time: .zero, value: -side, easing: .easeInOut), .init(time: end, value: side, easing: .linear)]))
        }
    }
}

extension EditModel {
    /// Stili delle scritte: quelli già pronti nell'app più alcuni pensati per i modelli.
    static func style(_ name: String) -> TextStyle {
        var s = TextStyle()
        switch name {
        case "Locandina": s.font = "Anton-Regular"; s.size = 0.17; s.animation = .slideUp
        case "Editoriale": s.font = "PlayfairDisplay-Bold"; s.size = 0.12; s.animation = .fade
        case "Mano": s.font = "Caveat-Bold"; s.size = 0.11; s.animation = .fade
        case "Colpo": s.font = "BebasNeue-Regular"; s.size = 0.2; s.animation = .pop
        case "Didascalia": s.weight = .semibold; s.size = 0.062; s.animation = .fade
        case "Diretta": s.weight = .semibold; s.size = 0.052; s.background = RGBA(1, 1, 1, 0.95); s.color = RGBA(0.05, 0.05, 0.06); s.hasShadow = false; s.animation = .pop
        case "Data": s.font = "Montserrat-ExtraBold"; s.size = 0.06; s.animation = .typewriter
        default: s = TextStyle.presets.first { $0.name == name }?.style ?? s
        }
        return s
    }
}
