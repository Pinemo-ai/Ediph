import EditorCore
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

/// Tutte le tracce in un elenco: silenzio, visibilità, blocco e ordine dei livelli.
struct TracksPanel: View {
    let session: EditorSession

    var body: some View {
        let project = session.project
        PanelFrame(session: session, title: "Tracce") {
            ForEach(session.layout.displayOrder(project).map { project.tracks[$0] }) { track in
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.name(track.kind)).font(.footnote)
                        Text(track.clips.count == 1 ? "1 clip" : "\(track.clips.count) clip")
                            .font(.caption2).foregroundStyle(Color.gray)
                    }
                    Spacer()
                    if track.kind != .main, track.kind != .audio {
                        icon("Porta sopra", "chevron.up", isOn: false) { session.perform { try $0.moveTrack(track.id, up: true) } }
                            .disabled(!canMove(track, up: true))
                        icon("Porta sotto", "chevron.down", isOn: false) { session.perform { try $0.moveTrack(track.id, up: false) } }
                            .disabled(!canMove(track, up: false))
                    }
                    if track.kind == .main || track.kind == .overlay || track.kind == .audio {
                        icon(track.isMuted ? "Riattiva l'audio" : "Silenzia", track.isMuted ? "speaker.slash.fill" : "speaker.wave.2",
                             isOn: track.isMuted) { toggle(track.id, \.isMuted) }
                    }
                    if track.kind != .audio {
                        icon(track.isHidden ? "Mostra" : "Nascondi", track.isHidden ? "eye.slash.fill" : "eye",
                             isOn: track.isHidden) { toggle(track.id, \.isHidden) }
                    }
                    icon(track.isLocked ? "Sblocca" : "Blocca", track.isLocked ? "lock.fill" : "lock.open",
                         isOn: track.isLocked) { toggle(track.id, \.isLocked) }
                }
                .frame(minHeight: 48)
            }
        }
    }

    private func canMove(_ track: Track, up: Bool) -> Bool {
        var copy = session.project
        return (try? copy.moveTrack(track.id, up: up)) != nil
    }

    private func toggle(_ id: Track.ID, _ key: WritableKeyPath<Track, Bool>) {
        session.perform { try $0.updateTrack(id) { $0[keyPath: key].toggle() } }
    }

    private func icon(_ title: String, _ name: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(title, systemImage: name, action: action)
            .labelStyle(.iconOnly)
            .foregroundStyle(isOn ? Color.yellow : Color.white)
            .frame(width: 44, height: 44)
    }

    static func name(_ kind: Track.Kind) -> String {
        switch kind {
        case .main: "Principale"
        case .overlay: "Sovrapposizione"
        case .text: "Testo"
        case .sticker: "Sticker"
        case .adjustment: "Regolazione"
        case .audio: "Audio"
        }
    }
}

/// Effetti vocali ed equalizzatore, dentro il pannello Audio.
struct VoiceSection: View {
    let session: EditorSession
    @State private var gains: [Double] = []
    static let names: [(title: String, value: VoiceEffect?)] = [
        ("Originale", nil), ("Pulita", .clean), ("Telefono", .telephone), ("Sala", .hall),
        ("Acuta", .high), ("Profonda", .deep), ("Robot", .robot),
    ]

    var body: some View {
        let recipe = session.soundRecipe
        VStack(alignment: .leading, spacing: 4) {
            Text("Voce").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: Self.names.map { ($0.title, $0.value) }, selection: .some(recipe.effect)) { effect in
                change { $0.effect = effect }
            }
            Text("Pulita toglie rumori e musica di sottofondo.").font(.caption2).foregroundStyle(Color.gray)
            Text("Equalizzatore").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: SoundRecipe.presets.map { ($0.title, $0.gains) }, selection: current) { gains = $0 }
            ForEach(Array(SoundRecipe.bands.enumerated()), id: \.offset) { item in
                HStack {
                    Text(item.element < 1000 ? "\(Int(item.element)) Hz" : String(format: "%g kHz", item.element / 1000))
                        .font(.footnote).frame(width: 64, alignment: .leading)
                    Slider(value: Binding(get: { current[item.offset] }, set: { new in
                        var next = current
                        next[item.offset] = abs(new) < 0.6 ? 0 : new
                        gains = next
                    }), in: -12...12)
                    .accessibilityLabel("Banda \(Int(item.element)) hertz")
                    Text(String(format: "%+.0f dB", current[item.offset])).font(.caption2).frame(width: 48, alignment: .trailing)
                }
            }
            Button("Applica l'equalizzatore") { change { $0.equalizer = current } }
                .frame(minHeight: 44)
                .disabled(current == recipe.equalizer)
        }
        .disabled(session.job != nil)
        .onChange(of: recipe) { gains = [] }
    }

    /// Valori in prova; senza modifiche, quelli già applicati.
    private var current: [Double] { gains.isEmpty ? session.soundRecipe.equalizer : gains }

    private func change(_ edit: (inout SoundRecipe) -> Void) {
        var recipe = session.soundRecipe
        edit(&recipe)
        session.setSound(recipe)
    }
}

/// Musica e video in sincrono: a mano, al millesimo, o in automatico.
struct SyncSection: View {
    let session: EditorSession
    let isAudioTrack: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sincronia: anticipa o ritarda il suono (millesimi di secondo)").font(.caption2).foregroundStyle(Color.gray)
            HStack(spacing: 6) {
                ForEach([-100.0, -10, -1, 1, 10, 100], id: \.self) { ms in
                    Button(String(format: "%+.0f", ms)) { session.nudgeSound(milliseconds: ms) }
                        .font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .buttonStyle(.plain)
                        .accessibilityLabel(ms < 0 ? "Anticipa di \(Int(-ms)) millesimi" : "Ritarda di \(Int(ms)) millesimi")
                }
            }
            if isAudioTrack {
                Button("Allinea al video che contiene lo stesso brano", systemImage: "waveform.path.ecg") { session.alignMusicToVideo() }
                    .font(.footnote).frame(minHeight: 44).disabled(session.job != nil)
                Button("Adatta la durata alla fine del video", systemImage: "arrow.left.and.right") { session.fitMusicToVideo() }
                    .font(.footnote).frame(minHeight: 44)
            }
        }
    }
}

/// Un effetto che scatta sui battiti, dentro il pannello Effetti.
struct PulseSection: View {
    let session: EditorSession
    let effects: [EffectInfo]
    @State private var kind = Effect.Kind.zoom
    @State private var amount = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("A tempo di musica").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: effects.map { ($0.title, $0.kind) }, selection: kind) { kind = $0 }
            HStack {
                Text("Forza").font(.footnote)
                Slider(value: Binding(get: { amount }, set: { amount = $0 }), in: 0.1...1).accessibilityLabel("Forza")
            }
            ChoiceRow(options: [("Ogni battito", 1), ("Ogni 2", 2), ("Ogni 4", 4), ("Ogni 8", 8)], selection: nil) { every in
                session.pulse(kind, every: every, amount: amount)
            }
        }
        .disabled(session.job != nil)
        .onAppear { if !effects.contains(where: { $0.kind == kind }) { kind = effects.first?.kind ?? kind } }
    }
}

/// Velocità di un piccolo tratto, dentro il pannello Velocità.
struct ShortSpeedSection: View {
    let session: EditorSession
    @State private var length = 0.5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Solo un tratto, a partire dal cursore").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: [("0,05 s", 0.05), ("0,1 s", 0.1), ("0,25 s", 0.25), ("0,5 s", 0.5), ("1 s", 1), ("2 s", 2)], selection: length) { length = $0 }
            ChoiceRow(options: [("0,25x", 0.25), ("0,5x", 0.5), ("0,75x", 0.75), ("0,9x", 0.9), ("1,1x", 1.1), ("1,5x", 1.5), ("2x", 2), ("4x", 4)],
                      selection: nil) { session.changeSpeedAtPlayhead(seconds: length, to: $0) }
        }
    }
}

/// Karaoke: base senza voce e testo a tempo, da file .lrc o battendo le righe mentre la musica suona.
struct KaraokePanel: View {
    let session: EditorSession
    @State private var lyrics = ""
    @State private var lines: [String] = []
    @State private var taps: [Double] = []
    @State private var music: Clip?
    @State private var picksFile = false

    /// Tempo medio di reazione tra l'ascolto e il tocco.
    private static let reaction = 0.12

    var body: some View {
        PanelFrame(session: session, title: "Karaoke") {
            if let music { recording(music) } else { setup }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]) { result in
            guard case .success(let url) = result, let clip = session.selectedClip else { return }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                session.message = "File non leggibile"
                return
            }
            let timed = Karaoke.parse(lrc: text)
            // Un testo senza tempi si può comunque battere a mano.
            if timed.isEmpty { lyrics = text } else { session.makeKaraoke(timed, music: clip) }
        }
        .onDisappear { if music != nil { session.engine.pause() } }
    }

    @ViewBuilder private var setup: some View {
        let level = session.soundRecipe.voiceLevel
        Text("Voce del brano").font(.caption2).foregroundStyle(Color.gray)
        ChoiceRow(options: [("Intatta", nil), ("Guida leggera", 0.25), ("Tolta", 0.0)] as [(title: String, value: Double?)],
                  selection: .some(level)) { new in
            var recipe = session.soundRecipe
            recipe.voiceLevel = new
            session.setSound(recipe)
        }
        .disabled(session.job != nil)
        Text("Testo a tempo").font(.caption2).foregroundStyle(Color.gray)
        TextField("Incolla qui il testo, una riga per verso", text: $lyrics, axis: .vertical)
            .lineLimit(3...6)
            .textFieldStyle(.roundedBorder)
        Button("Batti le righe a tempo", systemImage: "hand.tap") { start() }
            .frame(minHeight: 44)
            .disabled(Karaoke.lines(of: lyrics).isEmpty)
        Button("Importa un file .lrc con i tempi", systemImage: "doc.text") { picksFile = true }
            .frame(minHeight: 44)
        Text("Il nuovo testo sostituisce i sottotitoli già presenti.").font(.caption2).foregroundStyle(Color.gray)
    }

    @ViewBuilder private func recording(_ clip: Clip) -> some View {
        let next = taps.count
        Text(next == 0 ? "Tocca quando comincia ogni riga" : lines[next - 1]).font(.headline)
        Text(next < lines.count ? "Prossima: " + lines[next] : "Testo finito").font(.footnote).foregroundStyle(Color.gray)
        Button { tap(clip) } label: {
            Text(next < lines.count ? "Riga \(next + 1) di \(lines.count)" : "Fine dell'ultima riga")
                .frame(maxWidth: .infinity, minHeight: 72)
        }
        .buttonStyle(.borderedProminent)
        HStack {
            Button("Indietro di una riga") { back(clip) }.disabled(taps.isEmpty)
            Spacer()
            Button("Termina") { finish(clip, end: nil) }.disabled(taps.isEmpty)
            Button("Annulla", role: .cancel) { session.engine.pause(); music = nil }
        }
        .font(.footnote)
        .frame(minHeight: 44)
    }

    private func start() {
        guard let clip = session.selectedClip else { return }
        lines = Karaoke.lines(of: lyrics)
        taps = []
        music = clip
        session.engine.seek(to: clip.start, exact: true)
        if !session.engine.isPlaying { session.engine.togglePlayback() }
    }

    private func tap(_ clip: Clip) {
        guard let now = session.musicTime(of: clip) else { return }
        let time = max(taps.last.map { $0 + 0.05 } ?? 0, now - Self.reaction)
        if taps.count < lines.count { taps.append(time) } else { finish(clip, end: time) }
    }

    /// Toglie l'ultimo tocco e fa riascoltare due secondi prima.
    private func back(_ clip: Clip) {
        guard taps.popLast() != nil else { return }
        session.engine.seek(to: max(clip.start, session.engine.currentTime - .init(seconds: 4)), exact: true)
    }

    private func finish(_ clip: Clip, end: Double?) {
        session.engine.pause()
        music = nil
        var timed = zip(lines, taps).map { LyricLine(text: $0, start: $1) }
        if let end, !timed.isEmpty { timed[timed.count - 1].end = end }
        session.makeKaraoke(timed, music: clip)
    }
}

/// Taglio a tempo, visibile quando la musica selezionata ha i battiti.
struct BeatCutSection: View {
    let session: EditorSession
    let music: Clip.ID
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(count) battiti trovati: le clip si agganciano a questi punti. Monta a tempo, con uno stacco ogni:")
                .font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: [("1 battito", 1), ("2 battiti", 2), ("4 battiti", 4), ("8 battiti", 8)], selection: nil) { every in
                session.perform { try $0.cutToBeats(of: music, every: every) }
            }
        }
    }
}

/// Rallentatore con fotogrammi generati, dentro il pannello Velocità.
struct SmoothMotionSection: View {
    let session: EditorSession
    let clip: Clip

    var body: some View {
        let isSlow = clip.speed.points.contains { $0.speed < 1 }
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Movimento fluido", isOn: Binding(get: { clip.media?.smooth != nil }, set: { session.setSmoothMotion($0) }))
                .frame(minHeight: 44)
                .disabled(!SlowMotion.isSupported || session.job != nil || (!isSlow && clip.media?.smooth == nil))
            Text(SlowMotion.isSupported
                ? "Genera i fotogrammi mancanti nei tratti rallentati. Se cambi la velocità va riattivato."
                : "Questo iPhone non può generare fotogrammi: il rallentatore ripete quelli esistenti.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
    }
}
