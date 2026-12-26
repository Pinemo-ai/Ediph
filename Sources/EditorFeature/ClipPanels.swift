import EditorCore
import RenderEngine
import SwiftUI

// MARK: - Testo

struct TextPanel: View {
    let session: EditorSession
    @FocusState private var isEditing: Bool

    private var text: TextContent? {
        if case .text(let text) = session.selectedClip?.content { return text }
        return nil
    }
    private var style: TextStyle { text?.style ?? TextStyle() }

    var body: some View {
        PanelFrame(session: session, title: text?.pitch == nil ? "Testo" : "Nota cantata") {
            if let overlay = text?.pitch { PitchOptions(session: session, overlay: overlay) } else {
            TextField("Scrivi qui", text: Binding(get: { text?.string ?? "" }, set: { new in
                session.dragClip { clip, _ in
                    guard case .text(var text) = clip.content else { return }
                    text.string = new
                    text.words = []         // i tempi delle parole non valgono più
                    clip.content = .text(text)
                }
            }), axis: .vertical)
            .lineLimit(1...3)
            .textFieldStyle(.roundedBorder)
            .focused($isEditing)
            .onChange(of: isEditing) {
                // Tutta la digitazione è un solo passo di annullamento.
                if isEditing { session.beginInteraction() } else { session.endInteraction() }
            }
            .onDisappear { if isEditing { session.endInteraction() } }
            }

            ChoiceRow(options: TextStyle.presets.map { ($0.name, $0.style) }, selection: style) { apply($0) }
            ParameterSlider(session: session, title: "Dimensione", value: style.size, range: 0.03...0.3, fallback: 0.08) { size in
                session.dragClip { clip, _ in Self.edit(&clip) { $0.size = size } }
            }
            SwatchRow(selection: style.color) { c in change { $0.color = c } }
            labeled("Contorno") {
                ParameterSlider(session: session, title: "Contorno", value: style.strokeWidth, range: 0...0.2, fallback: 0) { w in
                    session.dragClip { clip, _ in Self.edit(&clip) { $0.strokeWidth = w } }
                }
            }
            labeled("Aspetto") {
                Toggle("Solo contorno", isOn: Binding(get: { style.isHollow == true }, set: { on in change { $0.isHollow = on ? true : nil } }))
                    .font(.footnote).frame(minHeight: 44)
                look("Alone", style.glow, 0...1) { $0.glow = $1 }
                look("Rilievo", style.depth, 0...0.3) { $0.depth = $1 }
                look("Spaziatura", style.spacing, 0...0.6) { $0.spacing = $1 }
            }
            labeled("Colore del contorno e dell'alone") { SwatchRow(selection: style.strokeColor) { c in change { $0.strokeColor = c } } }
            labeled("Sfumatura verso") { SwatchRow(selection: style.gradient ?? .clear, includesClear: true) { c in change { $0.gradient = c.a > 0 ? c : nil } } }
            labeled("Evidenziatore") { SwatchRow(selection: style.marker ?? .clear, includesClear: true) { c in change { $0.marker = c.a > 0 ? c : nil } } }
            labeled("Sfondo") { SwatchRow(selection: style.background, includesClear: true) { c in change { $0.background = c } } }
            labeled("Parola pronunciata") { SwatchRow(selection: style.highlight, includesClear: true) { c in change { $0.highlight = c } } }
            labeled("Carattere") {
                ChoiceRow(options: [("Normale", .standard), ("Tondo", .rounded), ("Grazie", .serif), ("Fisso", .mono)],
                          selection: style.design) { d in change { $0.design = d } }
                ChoiceRow(options: [("Chiaro", .regular), ("Medio", .semibold), ("Nero", .black)],
                          selection: style.weight) { w in change { $0.weight = w } }
                ChoiceRow(options: [("Sinistra", .left), ("Centro", .center), ("Destra", .right)],
                          selection: style.alignment) { a in change { $0.alignment = a } }
            }
            labeled("Animazione") {
                ChoiceRow(options: [("Nessuna", .none), ("Dissolvenza", .fade), ("Rimbalzo", .pop), ("Zoom", .zoom), ("Caduta", .drop), ("Giro", .spin),
                                    ("Dal basso", .slideUp), ("Dall'alto", .slideDown), ("Da destra", .slideLeft), ("Da sinistra", .slideRight)],
                          selection: style.animation) { a in change { $0.animation = a } }
            }
            labeled("Scrittura") {
                ChoiceRow(options: [("Macchina da scrivere", .typewriter), ("Con cursore", .cursor), ("Parola per parola", .words),
                                    ("Lettera per lettera", .letters), ("Decodifica", .decode)],
                          selection: style.animation) { a in change { $0.animation = a } }
            }
            labeled("Movimento continuo") {
                ChoiceRow(options: [("Onda", .wave), ("Battito", .pulse), ("Tremito", .shake), ("Insegna al neon", .flicker)],
                          selection: style.animation) { a in change { $0.animation = a } }
            }
            if text?.pitch == nil { SpeakSection(session: session) }
            Button("Metti il testo dietro la persona", systemImage: "person.and.background.dotted") { session.placeTextBehindPerson() }
                .font(.footnote).frame(minHeight: 44)
            if text?.isSubtitle == true {
                Button("Applica a tutti i sottotitoli") {
                    let style = style
                    session.perform { $0.restyleSubtitles(style) }
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(Color.gray)
            content()
        }
    }

    private func apply(_ new: TextStyle) { change { $0 = new } }

    private func look(_ title: String, _ value: Double?, _ range: ClosedRange<Double>, _ write: @escaping (inout TextStyle, Double?) -> Void) -> some View {
        ParameterSlider(session: session, title: title, value: value ?? 0, range: range, fallback: 0) { new in
            session.dragClip { clip, _ in Self.edit(&clip) { write(&$0, new > 0.005 ? new : nil) } }
        }
    }

    private func change(_ edit: @escaping (inout TextStyle) -> Void) {
        session.editClip { Self.edit(&$0, edit) }
    }

    private static func edit(_ clip: inout Clip, _ edit: (inout TextStyle) -> Void) {
        guard case .text(var text) = clip.content else { return }
        var style = text.style ?? TextStyle()
        edit(&style)
        text.style = style
        clip.content = .text(text)
    }
}

struct StickerPanel: View {
    let session: EditorSession
    private static let all = "😀 😂 😍 😎 🤯 🥳 😭 😡 👍 👏 🙏 💪 🔥 ✨ ⭐️ ❤️ 💯 ✅ ❌ ⚠️ ❓ ❗️ 👉 👇 ⬆️ ➡️ 🎉 🎬 🎵 📍 ⏰ 💡 💰 🚀 🏆 ☀️ 🌙 🌊 🍕 ☕️"
        .split(separator: " ").map(String.init)

    var body: some View {
        PanelFrame(session: session, title: "Sticker") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))], spacing: 6) {
                ForEach(Self.all, id: \.self) { name in
                    Button { session.addSticker(name) } label: { Text(name).font(.system(size: 32)) }
                        .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
    }
}

// MARK: - Audio

struct AudioPanel: View {
    let session: EditorSession

    var body: some View {
        PanelFrame(session: session, title: "Audio", onReset: {
            session.editClip { $0.volume = .init(1); $0.fadeIn = nil; $0.fadeOut = nil }
        }) {
            if let clip = session.selectedClip {
                ParameterSlider(session: session, title: "Volume", value: clip.volume.value(at: session.localTime),
                                range: 0...2, fallback: 1, format: { "\(Int(($0 * 100).rounded()))%" }) { v in
                    session.dragClip { $0.volume.set(v, at: $1) }
                }
                let limit = max(0.1, min(5, clip.duration.seconds / 2))
                ParameterSlider(session: session, title: "Entrata", value: clip.fadeIn?.seconds ?? 0, range: 0...limit,
                                fallback: 0, format: { String(format: "%.1f s", $0) }) { v in
                    session.dragClip { clip, _ in clip.fadeIn = v > 0.02 ? .init(seconds: v) : nil }
                }
                ParameterSlider(session: session, title: "Uscita", value: clip.fadeOut?.seconds ?? 0, range: 0...limit,
                                fallback: 0, format: { String(format: "%.1f s", $0) }) { v in
                    session.dragClip { clip, _ in clip.fadeOut = v > 0.02 ? .init(seconds: v) : nil }
                }
                action("Abbassa sotto la voce", "waveform.badge.minus") { session.duckUnderVoice() }
                if session.project.path(of: clip.id).map({ session.project.tracks[$0.track].isMagnetic }) ?? false { PauseSection(session: session) }
                action("Trova i battiti", "metronome") { session.detectBeats() }
                if let id = clip.media?.assetID, let beats = session.project.media[id]?.beats {
                    BeatCutSection(session: session, music: clip.id, count: beats.count)
                }
                SyncSection(session: session, isAudioTrack: session.project.path(of: clip.id).map { session.project.tracks[$0.track].kind == .audio } ?? false)
                VoiceSection(session: session)
                if clip.media?.audioDetached == false, session.project.path(of: clip.id).map({ session.project.tracks[$0.track].kind != .audio }) ?? false {
                    action("Separa l'audio", "scissors") { session.detachAudio() }
                }
            }
        }
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .font(.footnote)
    }
}

// MARK: - Velocità

struct SpeedPanel: View {
    let session: EditorSession

    private static let ramps: [(title: String, value: SpeedCurve)] = [
        ("Normale", .normal),
        ("Eroe", SpeedCurve(points: [.init(0, 2), .init(0.4, 0.4), .init(0.6, 0.4), .init(1, 2)])),
        ("Proiettile", SpeedCurve(points: [.init(0, 5), .init(0.3, 0.3), .init(0.7, 0.3), .init(1, 5)])),
        ("Salto", SpeedCurve(points: [.init(0, 0.6), .init(0.5, 6), .init(1, 0.6)])),
        ("Accelera", SpeedCurve(points: [.init(0, 0.5), .init(1, 3)])),
        ("Rallenta", SpeedCurve(points: [.init(0, 3), .init(1, 0.5)])),
    ]

    /// Scala logaritmica: 1x sta al centro, 0,1x in basso e 10x in alto.
    private static func toY(_ speed: Double) -> Double { (log10(speed) + 1) / 2 }
    private static func toSpeed(_ y: Double) -> Double { pow(10, y * 2 - 1) }

    var body: some View {
        PanelFrame(session: session, title: "Velocità", onReset: { set(.normal) }) {
            if let clip = session.selectedClip {
                let curve = clip.speed
                ParameterSlider(session: session, title: "Costante", value: Self.toY(curve.average), range: 0...1, fallback: 0.5,
                                format: { String(format: "%.2fx", Self.toSpeed($0)) }) { y in
                    drag(.constant((Self.toSpeed(y) * 20).rounded() / 20))
                }
                ChoiceRow(options: Self.ramps.map { ($0.title, $0.value) }, selection: curve) { set($0) }
                CurveEditor(points: Self.five(curve).map { Vec2($0.position, Self.toY($0.speed)) }, color: .yellow, fixedX: true,
                            evaluate: { Self.toY(curve.speed(at: $0)) },
                            onBegin: { session.beginInteraction() },
                            onChange: { points in
                                drag(SpeedCurve(points: points.map { p in
                                    // Aggancio a 1x: la velocità normale si ritrova facilmente.
                                    .init(p.x, abs(p.y - 0.5) < 0.03 ? 1 : Self.toSpeed(p.y))
                                }))
                            },
                            onEnd: { session.endInteraction() })
                    .frame(height: 150)
                HStack {
                    Text("0,1x in basso, 1x al centro, 10x in alto")
                    Spacer()
                    Text(String(format: "Durata %.1f s", clip.duration.seconds))
                }
                .font(.caption2).foregroundStyle(Color.gray)
                if let id = clip.media?.assetID, session.project.media[id]?.kind == .video {
                    SmoothMotionSection(session: session, clip: clip)
                }
                ShortSpeedSection(session: session)
            }
        }
    }

    /// Almeno cinque maniglie, anche partendo da una velocità costante.
    private static func five(_ curve: SpeedCurve) -> [SpeedCurve.Point] {
        curve.points.count >= 4 ? curve.points : [0, 0.25, 0.5, 0.75, 1].map { .init($0, curve.speed(at: $0)) }
    }

    private func set(_ curve: SpeedCurve) {
        guard let id = session.selection else { return }
        session.perform { try $0.setSpeed(curve, for: id) }
    }
    private func drag(_ curve: SpeedCurve) {
        guard let id = session.selection else { return }
        session.updateInteraction { try $0.setSpeed(curve, for: id) }
    }
}

// MARK: - Effetti

struct EffectsPanel: View {
    let session: EditorSession
    @State private var group = EffectInfo.Group.look

    var body: some View {
        PanelFrame(session: session, title: "Effetti", onReset: {
            session.editClip { clip in
                EffectInfo.all.forEach { clip.removeEffect($0.kind) }
                clip.removeEffect(.oneColor)
            }
        }) {
            if let clip = session.selectedClip {
                let usable = EffectInfo.all.filter { clip.content != .adjustment || $0.worksOnAdjustment }
                ParameterSlider(session: session, title: "Opacità", value: clip.opacity.value(at: session.localTime),
                                range: 0...1, fallback: 1) { v in session.dragClip { $0.opacity.set(v, at: $1) } }
                ChoiceRow(options: EffectInfo.Group.allCases.filter { g in usable.contains { $0.group == g } }.map { g in
                    // Un punto segnala i gruppi con effetti accesi.
                    (g.rawValue + (usable.contains { $0.group == g && clip.effect($0.kind) != nil } ? " •" : ""), g)
                }, selection: group) { group = $0 }
                ForEach(usable.filter { $0.group == group }, id: \.kind) { item in
                    ParameterSlider(session: session, title: item.title, value: session.parameter(item.kind, "amount", default: 0),
                                    range: 0...1, fallback: 0) { session.setParameter(item.kind, "amount", $0) }
                }
                if group == .look { oneColor(clip) }
                if clip.content != .adjustment, session.project.path(of: clip.id).map({ !session.project.tracks[$0.track].isMagnetic }) ?? false {
                    Text("Fusione con ciò che sta sotto").font(.caption2).foregroundStyle(Color.gray)
                    ChoiceRow(options: BlendMode.allCases.map { ($0.title, $0) }, selection: clip.blend ?? .normal) { mode in
                        session.editClip { $0.blend = mode == .normal ? nil : mode }
                    }
                }
                PulseSection(session: session, effects: usable.filter { $0.kind != .blur && $0.kind != .sharpen })
            }
        }
    }

    /// Resta un solo colore, tutto il resto in bianco e nero.
    @ViewBuilder private func oneColor(_ clip: Clip) -> some View {
        Toggle("Un colore solo", isOn: Binding(get: { session.selectedClip?.effect(.oneColor) != nil }, set: { on in
            session.editClip { clip in
                if on { clip.editEffect(.oneColor) { $0.parameters = ["hue": .init(0), "width": .init(0.06), "amount": .init(1)] } }
                else { clip.removeEffect(.oneColor) }
            }
        }))
        .font(.footnote)
        .frame(minHeight: 44)
        if clip.effect(.oneColor) != nil {
            ParameterSlider(session: session, title: "Tinta", value: session.parameter(.oneColor, "hue", default: 0), range: 0...1, fallback: 0,
                            format: { "\(Int($0 * 360))°" }) { session.setParameter(.oneColor, "hue", $0) }
            ParameterSlider(session: session, title: "Ampiezza", value: session.parameter(.oneColor, "width", default: 0.06),
                            range: 0.01...0.25, fallback: 0.06) { session.setParameter(.oneColor, "width", $0) }
        }
    }
}

struct MaskPanel: View {
    let session: EditorSession

    private var shape: Double {
        session.selectedClip?.effect(.mask) == nil ? 0 : session.parameter(.mask, "shape", default: 2)
    }

    var body: some View {
        PanelFrame(session: session, title: "Maschera", onReset: {
            session.editClip { $0.removeEffect(.mask); $0.removeEffect(.removeBackground); $0.removeEffect(.chromaKey) }
        }) {
            Toggle("Rimuovi lo sfondo (persone)", isOn: Binding(
                get: { session.selectedClip?.effect(.removeBackground) != nil },
                set: { on in
                    session.editClip { clip in
                        if on { clip.editEffect(.removeBackground) { _ in } } else { clip.removeEffect(.removeBackground) }
                    }
                }))
            .font(.footnote)
            .frame(minHeight: 44)
            .disabled(!isVideo)
            chromaKey
            ChoiceRow(options: [("Nessuna", 0.0), ("Rettangolo", 1.0), ("Ellisse", 2.0)], selection: shape) { new in
                session.editClip { clip in
                    if new == 0 { clip.removeEffect(.mask) } else { clip.editEffect(.mask) { $0.parameters["shape"] = .init(new) } }
                }
            }
            if shape > 0 {
                slider("Orizzontale", "x", 0...1, 0.5)
                slider("Verticale", "y", 0...1, 0.5)
                slider("Larghezza", "w", 0.02...0.75, 0.35)
                slider("Altezza", "h", 0.02...0.75, 0.35)
                slider("Rotazione", "rotation", -3.14...3.14, 0)
                slider("Sfumatura", "feather", 0...1, 0.1)
                Toggle("Inverti", isOn: Binding(
                    get: { session.parameter(.mask, "invert", default: 0) > 0.5 },
                    set: { on in session.editClip { $0.editEffect(.mask) { $0.parameters["invert"] = .init(on ? 1 : 0) } } }))
                .font(.footnote)
                .frame(minHeight: 44)
            }
        }
    }

    /// Telo verde o blu: rende trasparente un colore.
    @ViewBuilder private var chromaKey: some View {
        let isOn = session.selectedClip?.effect(.chromaKey) != nil
        Toggle("Telo verde (rendi trasparente un colore)", isOn: Binding(get: { isOn }, set: { on in
            session.editClip { clip in if on { Self.setKey(&clip, RGBA(0.1, 0.75, 0.25)) } else { clip.removeEffect(.chromaKey) } }
        }))
        .font(.footnote)
        .frame(minHeight: 44)
        if isOn {
            let color = RGBA(session.parameter(.chromaKey, "r", default: 0.1), session.parameter(.chromaKey, "g", default: 0.75),
                             session.parameter(.chromaKey, "b", default: 0.25))
            HStack {
                ColorPicker("Colore del telo", selection: Binding(get: { Color(red: color.r, green: color.g, blue: color.b) }, set: { new in
                    let c = new.resolve(in: EnvironmentValues())
                    session.editClip { Self.setKey(&$0, RGBA(Double(c.red), Double(c.green), Double(c.blue))) }
                }), supportsOpacity: false)
                .font(.footnote)
            }
            .frame(minHeight: 44)
            key("Tolleranza", "tolerance", 0.05...1.2, 0.35)
            key("Morbidezza", "soft", 0...1, 0.15)
            key("Riflesso", "spill", 0...1, 0.8)
        }
    }

    private static func setKey(_ clip: inout Clip, _ color: RGBA) {
        clip.editEffect(.chromaKey) {
            $0.parameters["r"] = .init(color.r)
            $0.parameters["g"] = .init(color.g)
            $0.parameters["b"] = .init(color.b)
        }
    }

    private func key(_ title: String, _ name: String, _ range: ClosedRange<Double>, _ fallback: Double) -> some View {
        ParameterSlider(session: session, title: title, value: session.parameter(.chromaKey, name, default: fallback),
                        range: range, fallback: fallback) { session.setParameter(.chromaKey, name, $0) }
    }

    private var isVideo: Bool {
        guard let id = session.selectedClip?.media?.assetID else { return false }
        return session.project.media[id]?.kind == .video
    }

    private func slider(_ title: String, _ key: String, _ range: ClosedRange<Double>, _ fallback: Double) -> some View {
        ParameterSlider(session: session, title: title, value: session.parameter(.mask, key, default: fallback),
                        range: range, fallback: fallback) { session.setParameter(.mask, key, $0) }
    }
}

// MARK: - Transizione

struct TransitionPanel: View {
    let session: EditorSession
    var body: some View {
        PanelFrame(session: session, title: "Transizione") {
            if let id = session.junction {
                let current = session.project.clip(id)?.transitionIn
                Button("Nessuna transizione") { session.setTransition(nil, seconds: 0, into: id) }
                    .font(.footnote).frame(minHeight: 44).disabled(current == nil)
                ForEach(EditorCore.Transition.Kind.groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title).font(.caption2).foregroundStyle(Color.gray)
                        ChoiceRow(options: group.items.map { ($0.title, $0.kind) }, selection: current?.kind) { kind in
                            session.setTransition(kind, seconds: current?.duration.seconds ?? 0.6, into: id)
                        }
                    }
                }
                if let current {
                    ParameterSlider(session: session, title: "Durata", value: current.duration.seconds, range: 0.1...2, fallback: 0.6,
                                    format: { String(format: "%.1f s", $0) }) { seconds in
                        session.updateInteraction {
                            try $0.setTransition(.init(kind: current.kind, duration: .init(seconds: seconds)), into: id)
                        }
                    }
                    Button("Applica a tutte le giunzioni") { session.applyTransitionToAll(current) }
                        .frame(minHeight: 44)
                }
            }
        }
    }
}

// MARK: - Formato e sottotitoli

struct FormatPanel: View {
    let session: EditorSession
    private static let sizes: [(title: String, value: [Int])] = [
        ("9:16", [1080, 1920]), ("16:9", [1920, 1080]), ("1:1", [1080, 1080]), ("4:5", [1080, 1350]), ("3:4", [1080, 1440]),
    ]

    var body: some View {
        let canvas = session.project.canvas
        PanelFrame(session: session, title: "Formato") {
            ChoiceRow(options: Self.sizes.map { ($0.title, $0.value) }, selection: [canvas.width, canvas.height]) { size in
                session.setCanvas { $0.width = size[0]; $0.height = size[1] }
            }
            ChoiceRow(options: [("24 fps", FrameRate.fps24), ("30 fps", .fps30), ("60 fps", .fps60)], selection: canvas.frameRate) { rate in
                session.setCanvas { $0.frameRate = rate }
            }
            Text("Posizioni e testi si adattano al nuovo formato senza spostarsi.")
                .font(.caption2).foregroundStyle(Color.gray)
            Toggle("Anteprima leggera", isOn: Binding(get: { session.usesProxies }, set: { session.setProxies($0) }))
                .frame(minHeight: 44)
                .disabled(session.job != nil)
            Text("Usa copie ridotte dei video 4K mentre monti. L'esportazione parte sempre dagli originali.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
    }
}

struct SubtitlePanel: View {
    let session: EditorSession
    @State private var languages: [Locale] = []
    @State private var language = "it_IT"
    @State private var preset = 1
    @State private var isLoaded = false

    var body: some View {
        PanelFrame(session: session, title: "Sottotitoli") {
            if !isLoaded {
                ProgressView()
            } else if languages.isEmpty {
                Text("I sottotitoli automatici non sono disponibili su questo iPhone.").font(.footnote)
            } else {
                Picker("Lingua", selection: $language) {
                    ForEach(languages, id: \.identifier) { locale in
                        Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                    }
                }
                .frame(minHeight: 44)
                ChoiceRow(options: TextStyle.presets.enumerated().map { ($0.element.name, $0.offset) }, selection: preset) { preset = $0 }
                Button("Crea i sottotitoli", systemImage: "captions.bubble") {
                    session.generateSubtitles(locale: Locale(identifier: language), style: TextStyle.presets[preset].style)
                }
                .frame(minHeight: 44)
                .disabled(session.job != nil)
                CorrectionSection(session: session)
                SubtitleFileSection(session: session)
                Text("Tutto avviene sull'iPhone. La prima volta può scaricare il modello della lingua. I sottotitoli già creati vengono sostituiti.")
                    .font(.caption2).foregroundStyle(Color.gray)
            }
        }
        .task {
            languages = await Transcriber.languages().sorted { $0.identifier < $1.identifier }
            // Italiano se c'è, altrimenti la lingua del telefono, altrimenti la prima.
            let codes = ["it", Locale.current.language.languageCode?.identifier ?? "en"]
            let match = codes.lazy.compactMap { code in languages.first { $0.language.languageCode?.identifier == code } }.first
            language = (match ?? languages.first)?.identifier ?? language
            isLoaded = true
        }
    }
}
