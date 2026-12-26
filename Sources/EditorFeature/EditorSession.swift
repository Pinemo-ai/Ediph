import EditorCore
import Foundation
import Observation
import RenderEngine

public enum Tool: String, Identifiable, CaseIterable, Sendable {
    case text, stickers, audio, speed, color, effects, mask, transition, subtitles, format, tracks, karaoke, pitch, steady, highlights, retouch, script
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .text: "Testo"
        case .stickers: "Sticker"
        case .audio: "Audio"
        case .speed: "Velocità"
        case .color: "Colore"
        case .effects: "Effetti"
        case .mask: "Maschera"
        case .transition: "Transizione"
        case .subtitles: "Sottotitoli"
        case .format: "Formato"
        case .tracks: "Tracce"
        case .karaoke: "Karaoke"
        case .pitch: "Intonazione"
        case .steady: "Stabilizza"
        case .highlights: "Clip brevi"
        case .retouch: "Migliora"
        case .script: "Trascrizione"
        }
    }

    func isAvailable(for clip: Clip?) -> Bool {
        switch self {
        case .stickers, .subtitles, .format, .tracks: return true
        case .transition: return false
        case .highlights, .script: return true
        case .steady, .retouch: return clip?.media != nil
        case .pitch: return clip == nil || clip?.media != nil
        case .text: if case .text = clip?.content { return true } else { return false }
        case .audio, .speed, .karaoke: return clip?.media != nil
        case .color: return clip != nil
        case .effects, .mask: return clip != nil
        }
    }
}

/// Stato unico dell'editor. Le viste leggono, i comandi passano tutti da qui:
/// ogni modifica produce un nuovo `Project`, entra nella cronologia, aggiorna
/// l'anteprima e programma il salvataggio.
@MainActor
@Observable
public final class EditorSession {
    public private(set) var project: Project
    public private(set) var selection: Clip.ID?
    public private(set) var layout = TimelineLayout()
    /// Tratto di timeline da disegnare: più largo dello schermo, cambia di rado.
    public private(set) var window = TimeSpan(start: .zero, duration: .init(seconds: 60))
    public private(set) var isInteracting = false
    public var message: String?
    /// Pannello aperto sotto la timeline.
    public var tool: Tool?
    /// Giunzione tra due clip scelta per la transizione.
    public private(set) var junction: Clip.ID?

    @ObservationIgnored public let engine: PlaybackEngine
    @ObservationIgnored public let store: ProjectStore
    @ObservationIgnored private var history: History<Project>
    @ObservationIgnored private var interactionBase: Project?
    @ObservationIgnored private var viewportWidth = 390.0
    @ObservationIgnored public let thumbnails = ThumbnailStore()
    @ObservationIgnored public let audio = AudioAnalyzer()
    public let recorder = VoiceRecorder()
    @ObservationIgnored private var voiceover: (id: UUID, url: URL, start: MediaTime)?

    public init(project: Project, store: ProjectStore) {
        self.project = project
        self.store = store
        history = History(project)
        engine = PlaybackEngine(mediaRoot: store.folder(project.id))
        engine.update(project)
        // Si riprende da dove si era rimasti.
        if let playhead = project.playhead { engine.seek(to: playhead, exact: true) }
        Task { await store.removeUnusedDerived(of: project) }
    }

    public var selectedClip: Clip? { selection.flatMap(project.clip) }
    public var canUndo: Bool { _ = project; return history.canUndo }
    public var canRedo: Bool { _ = project; return history.canRedo }

    // MARK: Modifiche

    /// Modifica singola: un passo di annullamento.
    public func perform(_ edit: (inout Project) throws -> Void) {
        var next = project
        do {
            try edit(&next)
            commit(next)
        } catch {
            report(error)
        }
    }

    /// Gesture continue (trascinamenti, slider). Ogni aggiornamento riparte dallo stato
    /// iniziale: gli errori non si sommano e alla fine resta un solo passo di annullamento.
    public func beginInteraction() {
        guard interactionBase == nil else { return }
        engine.pause()
        interactionBase = project
        isInteracting = true
    }

    public func updateInteraction(_ edit: (inout Project) throws -> Void) {
        guard var next = interactionBase else { return }
        do {
            try edit(&next)
            project = next
            engine.update(next)
        } catch {
            report(error)
        }
    }

    public func endInteraction(cancelled: Bool = false) {
        guard let base = interactionBase else { return }
        interactionBase = nil
        isInteracting = false
        if cancelled {
            project = base
            engine.update(base)
        } else {
            commit(project)
        }
    }

    private func commit(_ next: Project) {
        history.commit(next)
        show(next)
    }

    private func show(_ next: Project) {
        project = next
        if let selection, next.clip(selection) == nil { select(nil) }
        if let junction, next.clip(junction) == nil { self.junction = nil; if tool == .transition { tool = nil } }
        engine.update(next)
        Task { [store] in await store.scheduleSave(next) }
    }

    public func undo() { history.undo(); show(history.present) }
    public func redo() { history.redo(); show(history.present) }

    /// Errori nati nelle viste (importazione di file).
    func show(_ error: any Error) { report(error) }

    private func report(_ error: any Error) {
        message = switch error as? EditError {
        case .trackLocked: "La traccia è bloccata"
        case .outsideClip: "Porta il cursore sopra la clip"
        case .noAudio: "Questa clip non ha audio da separare"
        case .incompatibleTrack: "Operazione non disponibile su questa clip"
        case .clipNotFound: "Clip non trovata"
        case nil: Self.describe(error)
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case TranscriptionError.unavailable: "I sottotitoli automatici non sono disponibili su questo iPhone"
        case TranscriptionError.unsupportedLanguage: "Lingua non supportata"
        case TranscriptionError.noAudio: "Il montaggio non contiene voce da trascrivere"
        case CubeLUT.ParseError.unsupported1D: "Le LUT 1D non sono supportate: serve un file .cube 3D"
        case SubjectAnalyzer.AnalysisError.nothingFound: "Nessun soggetto riconoscibile in questa clip"
        case SubjectAnalyzer.AnalysisError.lost: "Il soggetto si perde subito: sposta il livello sopra qualcosa di ben visibile e riprova"
        case Upscaler.UpscalerError.unsupported: "Questo iPhone non può aumentare la risoluzione di questo video"
        case Upscaler.UpscalerError.alreadyLarge: "Il video è già più grande del Full HD"
        case Stabilizer.StabilizerError.tooShort: "La clip è troppo breve da stabilizzare"
        case Stabilizer.StabilizerError.noDetail: "L'immagine ha troppo pochi dettagli per misurare il movimento"
        case SpeechMaker.SpeechError.empty: "Non c'è nulla da leggere"
        case SlowMotion.SlowMotionError.unsupported: "Questo iPhone non può generare fotogrammi"
        case SlowMotion.SlowMotionError.notNeeded: "La clip è già fluida a questa velocità"
        case VoiceProcessor.ProcessingError.noAudio: "Questa clip non ha audio"
        case VoiceProcessor.ProcessingError.unsupported: "Elaborazione non disponibile su questo iPhone"
        case is CubeLUT.ParseError: "Il file .cube non è valido"
        case PhotoLibrary.SaveError.denied: "Consenti l'accesso a Foto in Impostazioni"
        default: error.localizedDescription
        }
    }

    // MARK: Comandi della barra

    public func splitAtPlayhead() {
        let time = engine.currentTime.rounded(to: project.canvas.frameRate)
        // Senza selezione si taglia la clip principale sotto il cursore.
        let target = selection ?? project.tracks.first(where: \.isMagnetic)?
            .clips.last { $0.span.contains(time) }?.id
        guard let target else { message = "Nessuna clip sotto il cursore"; return }
        var created: Clip.ID?
        perform { created = try $0.split(target, at: time) }
        if let created { select(created) }
    }

    public func deleteSelection() {
        guard let selection else { return }
        perform { try $0.rippleDelete(selection) }
    }

    public func detachAudio() {
        guard let selection else { return }
        perform { try $0.detachAudio(selection) }
    }

    public func setTransition(_ kind: Transition.Kind?, seconds: Double, into id: Clip.ID) {
        perform {
            try $0.setTransition(kind.map { Transition(kind: $0, duration: .init(seconds: seconds)) }, into: id)
        }
    }

    public func applyTransitionToAll(_ transition: Transition) {
        perform { project in
            for clip in project.tracks.first(where: \.isMagnetic)?.clips.dropFirst() ?? [] {
                try project.setTransition(transition, into: clip.id)
            }
        }
    }

    public func duplicateSelection() {
        guard let selection else { return }
        var created: Clip.ID?
        perform { created = try $0.duplicate(selection) }
        if let created { self.selection = created }
    }

    public func toggleOverlay() {
        guard let selection else { return }
        perform { try $0.toggleOverlay(selection) }
    }

    // MARK: Parametri della clip selezionata

    /// Istante corrente relativo alla clip selezionata.
    public var localTime: MediaTime {
        guard let clip = selectedClip else { return .zero }
        return (engine.currentTime - clip.start).clamped(.zero, clip.duration)
    }

    /// La clip selezionata com'era all'inizio del gesto in corso.
    var baseClip: Clip? { selection.flatMap { id in (interactionBase ?? project).clip(id) } }

    /// Modifica singola alla clip selezionata.
    public func editClip(_ change: @escaping (inout Clip) -> Void) {
        guard let selection else { return }
        perform { try $0.update(selection, change) }
    }

    /// Modifica continua: va tra `beginInteraction` e `endInteraction`.
    public func dragClip(_ change: @escaping (inout Clip, MediaTime) -> Void) {
        guard let selection else { return }
        let local = localTime
        updateInteraction { try $0.update(selection) { change(&$0, local) } }
    }

    /// Scrive un parametro di effetto, con keyframe se il parametro è già animato.
    public func setParameter(_ kind: Effect.Kind, _ key: String, _ value: Double) {
        dragClip { clip, local in
            clip.editEffect(kind) { effect in
                var parameter = effect.parameters[key] ?? Animatable(value)
                parameter.set(value, at: local)
                effect.parameters[key] = parameter
            }
        }
    }

    public func parameter(_ kind: Effect.Kind, _ key: String, default fallback: Double) -> Double {
        selectedClip?.effects.first { $0.kind == kind }?.parameters[key]?.value(at: localTime) ?? fallback
    }

    public func toggleKeyframe() {
        let local = localTime, tolerance = project.canvas.frameRate.frameDuration
        editClip { $0.toggleTransformKeyframe(at: local, tolerance: tolerance) }
    }

    public var isOnKeyframe: Bool {
        let local = localTime, tolerance = project.canvas.frameRate.frameDuration.ticks
        return selectedClip?.transform.scale.keyframes.contains { abs(($0.time - local).ticks) <= tolerance } ?? false
    }

    // MARK: Aggiunta di contenuti

    /// Aggiunge un file già copiato nella cartella `media` del progetto, dove si trova il cursore.
    @discardableResult
    public func add(_ asset: MediaAsset, after previous: Clip.ID? = nil) -> Clip.ID {
        let now = engine.currentTime
        // Un'immagine non ha durata propria: quattro secondi, poi si allunga a piacere.
        let duration = asset.kind == .image ? MediaTime(seconds: 4) : asset.duration
        let clip = Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: duration))),
                        start: now, duration: duration)
        perform { project in
            project.media[asset.id] = asset
            if asset.kind == .audio {
                project.place(clip, onKind: .audio)
            } else {
                project.insertIntoMain(clip, at: now, after: previous)
            }
        }
        return clip.id
    }

    public func addText() {
        let clip = Clip(content: .text(.init(string: "Il tuo testo", style: TextStyle.presets[0].style)),
                        start: engine.currentTime, duration: .init(seconds: 3))
        perform { $0.place(clip, onKind: .text) }
        selection = clip.id
        tool = .text
    }

    public func addSticker(_ name: String) {
        let clip = Clip(content: .sticker(name: name), start: engine.currentTime, duration: .init(seconds: 3))
        perform { $0.place(clip, onKind: .sticker) }
        selection = clip.id
        tool = nil
    }

    public func addAdjustment() {
        let start = engine.currentTime
        let end = max(project.duration, start + MediaTime(seconds: 1))
        let clip = Clip(content: .adjustment, start: start, duration: min(end - start, .init(seconds: 5)))
        perform { $0.place(clip, onKind: .adjustment) }
        selection = clip.id
        tool = .color
    }

    public func setCanvas(_ change: (inout Canvas) -> Void) {
        perform { change(&$0.canvas) }
    }

    // MARK: Lavori in background

    /// Un solo lavoro lungo per volta, con descrizione e annullamento.
    public private(set) var job: String?
    @ObservationIgnored private var jobTask: Task<Void, Never>?

    public func cancelJob() { jobTask?.cancel() }

    /// Avanzamento nel banner del lavoro in corso. Arriva da altri thread, anche dopo la fine.
    private func progress(_ title: String) -> @Sendable (Double) -> Void {
        { [weak self] value in
            let text = "\(title) \(Int(value * 100))%"
            Task { @MainActor in
                guard let self, let job = self.job, job.hasPrefix(title), job != text else { return }
                self.job = text
            }
        }
    }

    func run(_ title: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { message = "Attendi la fine di: \(job ?? "")"; return }
        job = title
        jobTask = Task {
            do {
                try await work()
            } catch is CancellationError {
            } catch {
                report(error)
            }
            job = nil
        }
    }

    public func url(of clip: Clip) -> URL? {
        guard let reference = clip.media, let asset = project.media[reference.assetID] else { return nil }
        return store.folder(project.id).appendingPathComponent(asset.relativePath)
    }

    public func detectBeats() {
        guard let clip = selectedClip, let url = url(of: clip), let id = clip.media?.assetID else { return }
        run("Ricerca dei battiti") { [self] in
            let beats = try await audio.beats(for: url)
            try Task.checkCancellation()
            guard !beats.isEmpty else { message = "Nessun ritmo riconoscibile in questo brano"; return }
            perform { $0.media[id]?.beats = beats }
        }
    }

    /// Abbassa la clip audio selezionata dove si parla nelle altre clip.
    public func duckUnderVoice() {
        guard let music = selection else { return }
        run("Analisi della voce") { [self] in
            var voice: [TimeSpan] = []
            for track in project.tracks where !track.isMuted {
                for clip in track.clips where clip.id != music {
                    guard let m = clip.media, !m.audioDetached, project.media[m.assetID]?.hasAudio == true,
                          let url = url(of: clip), let levels = await audio.levels(for: url) else { continue }
                    try Task.checkCancellation()
                    voice += VoiceActivity.spans(levels).compactMap { clip.timelineSpan(ofSource: $0) }
                }
            }
            guard !voice.isEmpty else { message = "Nessuna voce trovata nelle altre clip"; return }
            perform { try $0.duck(music, under: voice) }
        }
    }

    public func generateSubtitles(locale: Locale, style: TextStyle) {
        run("Trascrizione") { [self] in
            let words = try await Transcriber(mediaRoot: store.folder(project.id)).words(in: project, locale: locale)
            try Task.checkCancellation()
            let clips = SubtitleBuilder.clips(from: words, style: style)
            guard !clips.isEmpty else { message = "Nessuna parola riconosciuta"; return }
            let known = Self.corrections
            perform { project in
                project.replaceSubtitles(with: clips)
                // I nomi già corretti una volta non vanno corretti di nuovo.
                for (wrong, right) in known { project.correctSubtitles(wrong, to: right) }
            }
        }
    }

    // MARK: Parlato

    private static let correctionsKey = "subtitleCorrections"
    /// Vocabolario personale: vale per tutti i progetti di questo telefono.
    static var corrections: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: correctionsKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: correctionsKey) }
    }

    public func correctSubtitles(_ wrong: String, to right: String, remember: Bool) {
        var count = 0
        perform { count = $0.correctSubtitles(wrong, to: right) }
        if remember { Self.corrections[wrong.lowercased()] = right }
        message = count == 0 ? "Parola non trovata nei sottotitoli" : count == 1 ? "Corretta una volta" : "Corretta \(count) volte"
    }

    /// Pause trovate e non ancora tolte: l'utente vede quante sono prima di decidere.
    public private(set) var pauses: [TimeSpan] = []

    public func findPauses(longerThan minimum: Double) {
        run("Ricerca delle pause") { [self] in
            var found: [TimeSpan] = []
            for clip in project.tracks.first(where: \.isMagnetic)?.clips ?? [] {
                guard let m = clip.media, project.media[m.assetID]?.hasAudio == true, let url = url(of: clip),
                      let levels = await audio.levels(for: url) else { continue }
                try Task.checkCancellation()
                let voice = VoiceActivity.spans(levels, joinGap: 0.2).compactMap { clip.timelineSpan(ofSource: $0) }
                // Una clip senza voce è un'immagine di copertura, non una pausa.
                if !voice.isEmpty { found += Silence.gaps(in: clip.span, voice: voice, minimum: minimum) }
            }
            pauses = found
            if found.isEmpty { message = "Nessuna pausa così lunga" }
        }
    }

    public func removePauses() {
        let gaps = pauses
        pauses = []
        selection = nil
        perform { try $0.removeSilences(gaps) }
    }

    public func forgetPauses() { pauses = [] }

    /// Legge il testo selezionato e mette la voce sotto, allo stesso istante.
    public func speakSelection(voice: String?, rate: Double, pitch: Double) {
        guard let clip = selectedClip, case .text(let text) = clip.content else { return }
        let id = UUID(), folder = store.mediaFolder(project.id)
        let url = folder.appendingPathComponent("\(id.uuidString).caf")
        run("Lettura del testo") { [self] in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await SpeechMaker().speak(text.string, voice: voice, rate: rate, pitch: pitch, to: url)
            let asset = try await MediaImporter.describe(url, id: id, name: "Voce sintetica", kind: .audio)
            let sound = Clip(content: .media(.init(assetID: id, sourceRange: .init(start: .zero, duration: asset.duration))),
                             start: clip.start, duration: asset.duration)
            perform {
                $0.media[id] = asset
                $0.place(sound, onKind: .audio)
                // Il testo resta a schermo almeno finché viene letto.
                if asset.duration > clip.duration { try $0.update(clip.id) { $0.duration = asset.duration } }
            }
        }
    }

    // MARK: Immagine

    public func freezeFrame(seconds: Double = 2) {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        let time = engine.currentTime.rounded(to: project.canvas.frameRate)
        guard clip.span.contains(time), let source = clip.sourceTime(atLocal: time - clip.start) else {
            message = "Porta il cursore sopra la clip"
            return
        }
        let id = UUID(), path = "media/\(id.uuidString).jpg", target = store.folder(project.id).appendingPathComponent(path)
        run("Fermo immagine") { [self] in
            try await StillFrame.save(from: url, at: source, to: target)
            let image = MediaAsset(id: id, kind: .image, name: "Fermo immagine", relativePath: path, duration: .zero, hasAudio: false)
            var created: Clip.ID?
            perform { created = try $0.freeze(clip.id, at: time, image: image, duration: .init(seconds: seconds)) }
            if let created { selection = created }
        }
    }

    public func placeTextBehindPerson() {
        guard let id = selection else { return }
        perform { try $0.placeBehindPerson(id) }
    }

    /// nil toglie la stabilizzazione. L'analisi si fa una volta: cambiare intensità è immediato.
    public func stabilize(_ strength: Stabilization.Strength?) {
        guard let clip = selectedClip, let url = url(of: clip), let span = clip.media?.sourceRange else { return }
        func write(_ steady: Stabilization?) {
            perform {
                try $0.update(clip.id) {
                    guard var m = $0.media else { return }
                    m.steady = steady
                    $0.content = .media(m)
                }
            }
        }
        guard let strength else { write(nil); return }
        if var ready = clip.media?.steady, ready.start <= span.start.seconds + 0.1,
           ready.start + ready.step * Double(ready.path.count) >= span.end.seconds - 0.2 {
            ready.apply(strength)
            write(ready)
            return
        }
        run("Analisi del movimento") { [self] in
            var steady = try await Stabilizer().analyze(url, span: span, progress: progress("Analisi del movimento"))
            steady.apply(strength)
            write(steady)
        }
    }

    public func enhance(_ isOn: Bool) {
        guard let clip = selectedClip, let url = url(of: clip), let span = clip.media?.sourceRange else { return }
        func write(_ file: SmoothVideo?) {
            perform {
                try $0.update(clip.id) {
                    guard var m = $0.media else { return }
                    m.enhanced = file
                    // Le due elaborazioni riscrivono lo stesso video: resta l'ultima richiesta.
                    if file != nil { m.smooth = nil }
                    $0.content = .media(m)
                }
            }
        }
        guard isOn else { write(nil); return }
        let path = ProjectStore.derivedPath(), target = store.folder(project.id).appendingPathComponent(path)
        engine.pause()
        run("Aumento della risoluzione") { [self] in
            let done = try await Upscaler().process(url, span: span, to: target, status: { [weak self] text in
                Task { @MainActor in if self?.job != nil { self?.job = text } }
            }, progress: progress("Aumento della risoluzione"))
            write(.init(relativePath: path, span: done))
        }
    }

    /// Nasconde il volto più grande sotto il cursore e lo segue da lì in poi.
    public func coverFace(pixelated: Bool) {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        let local = localTime
        run("Ricerca del volto") { [self] in
            let analyzer = SubjectAnalyzer()
            guard let face = try await analyzer.largestFace(in: clip, url: url, at: local) else {
                message = "Nessun volto qui: porta il cursore dove si vede bene"
                return
            }
            let samples = try await analyzer.track(face.center, in: clip, url: url, from: local)
            let turn = try await CompositionBuilder.uprightToSource(of: url)
            // Un terzo più largo del volto: capelli e contorni bastano a riconoscere una persona.
            let size = Vec2(face.size.x * 0.68, face.size.y * 0.72)
            var created: Clip.ID?
            perform { created = try $0.cover(clip.id, following: samples, size: size, pixelated: pixelated, turn: turn) }
            if let created { selection = created }
        }
    }

    // MARK: Colore assistito

    public func correctColorsAutomatically() {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        let isImage = clip.media.flatMap { project.media[$0.assetID]?.kind } == .image
        run("Lettura dei colori") { [self] in
            guard let found = try await StillFrame.statistics(of: url, span: isImage ? nil : clip.media?.sourceRange) else { return }
            let values = ColorMatch.automatic(found)
            perform {
                try $0.update(clip.id) { clip in
                    clip.editEffect(.colorGrade) { effect in for (key, value) in values { effect.parameters[key] = .init(value) } }
                }
            }
        }
    }

    /// La clip selezionata prende i colori della precedente: due riprese diverse sembrano la stessa scena.
    public func matchPreviousClip() {
        guard let id = selection, let p = project.path(of: id), p.clip > 0 else { message = "Serve una clip prima di questa"; return }
        let previous = project.tracks[p.track].clips[p.clip - 1]
        guard let url = url(of: previous) else { return }
        let isImage = previous.media.flatMap { project.media[$0.assetID]?.kind } == .image
        run("Confronto dei colori") { [self] in
            try await matchColors(to: url, span: isImage ? nil : previous.media?.sourceRange, name: "Dalla clip precedente")
        }
    }

    func matchColors(to reference: URL, span: TimeSpan?, name: String) async throws {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        let isImage = clip.media.flatMap { project.media[$0.assetID]?.kind } == .image
        guard let target = try await StillFrame.statistics(of: reference, span: span),
              let source = try await StillFrame.statistics(of: url, span: isImage ? nil : clip.media?.sourceRange) else {
            throw MediaImporter.ImportError.unreadable
        }
        let folder = store.mediaFolder(project.id), file = "\(UUID().uuidString).cube"
        try await Task.detached {
            try ColorMatch.lut(from: source, to: target, title: name).text()
                .write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }.value
        perform {
            try $0.update(clip.id) { clip in
                clip.editEffect(.lut) {
                    $0.resource = "media/\(file)"
                    $0.parameters["amount"] = .init(0.85)
                }
            }
        }
    }

    // MARK: Trascrizione

    /// Parole del montaggio, con i tempi della timeline.
    public private(set) var script: [TextContent.Word] = []
    /// Il montaggio per cui la trascrizione è valida: qualunque altra modifica la rende vecchia.
    @ObservationIgnored private var scriptKey = 0
    public var isScriptCurrent: Bool { !script.isEmpty && scriptKey == project.structureKey }

    public func transcribe(locale: Locale) {
        run("Trascrizione") { [self] in
            script = try await Transcriber(mediaRoot: store.folder(project.id)).words(in: project, locale: locale)
            scriptKey = project.structureKey
            if script.isEmpty { message = "Nessuna parola riconosciuta" }
        }
    }

    /// Cancellare parole dal testo toglie quei tratti dal video.
    public func deleteWords(_ chosen: Set<Int>) {
        guard isScriptCurrent, !chosen.isEmpty else { return }
        let spans = Script.spans(removing: chosen, from: script)
        let rest = Script.words(script, after: chosen, removing: spans), before = project
        selection = nil
        perform { try $0.removeSilences(spans) }
        if project != before {
            script = rest
            scriptKey = project.structureKey
        }
    }

    public func importSubtitles(_ text: String) {
        let clips = SubRip.clips(from: text, style: TextStyle.presets[2].style)
        guard !clips.isEmpty else { message = "Il file non contiene sottotitoli leggibili"; return }
        perform { $0.replaceSubtitles(with: clips) }
    }

    // MARK: Clip brevi

    public private(set) var highlights: [Highlight] = []

    public func findHighlights(locale: Locale, length: ClosedRange<Double>) {
        run("Ricerca dei momenti migliori") { [self] in
            let words = try await Transcriber(mediaRoot: store.folder(project.id)).words(in: project, locale: locale)
            try Task.checkCancellation()
            highlights = await Task.detached { HighlightFinder.find(in: words, length: length) }.value
            if highlights.isEmpty { message = "Nessun tratto adatto: serve almeno mezzo minuto di parlato" }
        }
    }

    public func showHighlight(_ highlight: Highlight) {
        engine.seek(to: highlight.span.start, exact: true)
        if !engine.isPlaying { engine.togglePlayback() }
    }

    /// Crea un progetto a parte, verticale: quello lungo non si tocca.
    public func createShort(_ highlight: Highlight) {
        let source = project
        run("Creazione della clip") { [self] in
            var short = try source.excerpt(highlight.span, name: highlight.title)
            short.canvas.width = 1080
            short.canvas.height = 1920
            let from = store.mediaFolder(source.id), to = store.mediaFolder(short.id)
            let used = Set(short.tracks.flatMap(\.clips).compactMap { $0.media?.assetID })
            short.media = short.media.filter { used.contains($0.key) || used.contains($0.value.originalID ?? $0.key) }
            let result = short
            try await store.save(result)
            await Task.detached {
                // Su iPhone la copia è istantanea: i due progetti condividono gli stessi dati su disco.
                let names = Set(result.media.values.map(\.relativePath)).union(result.derivedPaths).map { ($0 as NSString).lastPathComponent }
                let resources = result.tracks.flatMap(\.clips).flatMap(\.effects).compactMap(\.resource).map { ($0 as NSString).lastPathComponent }
                for name in Set(names + resources) {
                    let target = to.appendingPathComponent(name)
                    if !FileManager.default.fileExists(atPath: target.path) {
                        try? FileManager.default.copyItem(at: from.appendingPathComponent(name), to: target)
                    }
                }
            }.value
            message = "Creato il progetto \u{201C}\(highlight.title)\u{201D}: lo trovi nell'elenco. Lì puoi usare Centra soggetto."
        }
    }

    /// Suono della clip selezionata: effetto, equalizzatore, karaoke.
    public var soundRecipe: SoundRecipe {
        selectedClip?.media.flatMap { project.media[$0.assetID]?.soundRecipe } ?? SoundRecipe()
    }

    /// Elabora il suono, o torna all'originale se la ricetta è neutra. Un file già pronto si riusa.
    public func setSound(_ recipe: SoundRecipe) {
        guard let id = selection, let assetID = selectedClip?.media?.assetID, let current = project.media[assetID],
              recipe != current.soundRecipe else { return }
        guard !recipe.isNeutral else {
            perform { try $0.restoreOriginalAudio(id) }
            return
        }
        let originalID = current.originalID ?? assetID
        if let ready = project.media.values.first(where: { $0.originalID == originalID && $0.soundRecipe == recipe }) {
            applyProcessed(ready, to: id)
            return
        }
        guard let original = project.media[originalID] else { return }
        let folder = store.folder(project.id)
        run(recipe.voiceLevel == nil ? "Elaborazione del suono" : "Separazione della voce") { [self] in
            let newID = UUID(), path = "media/\(newID.uuidString).m4a"
            try await VoiceProcessor().process(folder.appendingPathComponent(original.relativePath), recipe: recipe,
                                               to: folder.appendingPathComponent(path))
            var asset = MediaAsset(id: newID, kind: .audio, name: original.name, relativePath: path,
                                   duration: original.duration, hasAudio: true)
            asset.originalID = originalID
            asset.sound = recipe
            asset.beats = original.beats
            applyProcessed(asset, to: id)
        }
    }

    private func applyProcessed(_ asset: MediaAsset, to id: Clip.ID) {
        var result: Clip.ID?
        perform { result = try $0.useProcessedAudio(asset, for: id) }
        // Se l'audio è stato separato dal video, la selezione passa alla clip audio.
        if let result { selection = result }
    }

    // MARK: Rallentatore fluido e copie leggere

    public func setSmoothMotion(_ isOn: Bool) {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        guard isOn else {
            editSmooth(clip.id, nil)
            return
        }
        let rate = project.canvas.frameRate, path = ProjectStore.derivedPath()
        let target = store.folder(project.id).appendingPathComponent(path)
        engine.pause()
        run("Fotogrammi intermedi") { [self] in
            let span = try await SlowMotion().process(clip, url: url, rate: rate, to: target,
                                                      progress: progress("Fotogrammi intermedi"))
            guard project.clip(clip.id)?.speed == clip.speed else {
                message = "La velocità è cambiata durante l'elaborazione: ripetila"
                return
            }
            editSmooth(clip.id, .init(relativePath: path, span: span))
        }
    }

    private func editSmooth(_ id: Clip.ID, _ smooth: SmoothVideo?) {
        perform {
            try $0.update(id) {
                guard var m = $0.media else { return }
                m.smooth = smooth
                $0.content = .media(m)
            }
        }
    }

    public var usesProxies: Bool { project.media.values.contains { $0.proxyPath != nil } }

    /// Crea le copie leggere dei video oltre il Full HD, o torna agli originali.
    public func setProxies(_ isOn: Bool) {
        guard isOn else {
            perform { for id in $0.media.keys { $0.media[id]?.proxyPath = nil } }
            return
        }
        let videos = project.media.values.filter { $0.kind == .video && $0.proxyPath == nil }.sorted { $0.name < $1.name }
        let folder = store.folder(project.id)
        run("Copie leggere") { [self] in
            var made: [UUID: String] = [:]
            for (i, video) in videos.enumerated() {
                let url = folder.appendingPathComponent(video.relativePath)
                guard await ProxyMaker().isUseful(for: url) else { continue }
                let path = ProjectStore.derivedPath()
                let report = progress("Copie leggere"), count = Double(videos.count)
                try await ProxyMaker().make(from: url, to: folder.appendingPathComponent(path)) { report((Double(i) + $0) / count) }
                made[video.id] = path
            }
            guard !made.isEmpty else {
                message = usesProxies ? "Tutti i video 4K hanno già la copia leggera" : "Nessun video 4K: l'anteprima è già leggera"
                return
            }
            perform { for (id, path) in made { $0.media[id]?.proxyPath = path } }
        }
    }

    // MARK: Sincronia

    /// Anticipa o ritarda il suono di pochi millesimi. L'audio ancora dentro il video si separa prima.
    public func nudgeSound(milliseconds: Double) {
        guard let id = selection, let path = project.path(of: id) else { return }
        let isAudio = project.tracks[path.track].kind == .audio
        var target = id
        perform { project in
            if !isAudio { target = try project.detachAudio(id) }
            try project.nudgeAudio(target, by: .init(seconds: milliseconds / 1000))
        }
        selection = project.clip(target) == nil ? id : target
    }

    /// Cerca nel video lo stesso brano e porta la musica in sincrono al millesimo.
    public func alignMusicToVideo() {
        guard let music = selectedClip, let musicURL = url(of: music) else { return }
        guard let video = project.tracks.first(where: \.isMagnetic)?.clips
            .filter({ $0.span.overlaps(music.span) && $0.media.flatMap { project.media[$0.assetID]?.hasAudio } == true })
            .max(by: { $0.duration < $1.duration }), let videoURL = url(of: video), let span = video.media?.sourceRange else {
            message = "Metti la musica sotto un video in cui si sente lo stesso brano"
            return
        }
        run("Allineamento") { [self] in
            let reference = try await audio.samples(for: videoURL, span: .init(start: span.start, duration: min(span.duration, .init(seconds: 90))))
            let target = try await audio.samples(for: musicURL)
            let match = await Task.detached(priority: .userInitiated) {
                AudioAligner.match(reference: reference, target: target, rate: AudioAnalyzer.rate)
            }.value
            guard let match, match.isReliable else {
                message = "Nel video non riconosco questo brano: usa i pulsanti per regolare a mano"
                return
            }
            // Il riferimento parte da span.start: si riporta al tempo del file.
            let offset = match.offset - span.start.seconds
            guard let delta = project.nudge(aligning: music.id, to: video.id, offset: offset) else {
                message = "Riporta video e musica a velocità normale, poi riprova"
                return
            }
            perform { try $0.nudgeAudio(music.id, by: delta) }
        }
    }

    /// La musica finisce insieme al video, cambiando appena velocità.
    public func fitMusicToVideo() {
        guard let clip = selectedClip else { return }
        let end = project.tracks.first(where: \.isMagnetic)?.clips.last?.span.end ?? .zero
        guard end > clip.start else { return }
        perform { try $0.fit(clip.id, to: end - clip.start) }
    }

    public func changeSpeedAtPlayhead(seconds: Double, to speed: Double) {
        guard let id = selection else { return }
        let time = engine.currentTime
        var part: Clip.ID?
        perform { part = try $0.changeSpeed(of: id, from: time, length: .init(seconds: seconds), to: speed) }
        if let part { selection = part }
    }

    /// Fa pulsare un effetto sulla musica del progetto, cercando i battiti se mancano.
    public func pulse(_ kind: Effect.Kind, every: Int, amount: Double) {
        guard let id = selection else { return }
        let ready = project.allBeats
        if !ready.isEmpty {
            perform { try $0.pulse(kind, on: id, beats: ready, every: every, amount: amount) }
            return
        }
        guard let music = project.tracks.filter({ $0.kind == .audio }).flatMap(\.clips).max(by: { $0.duration < $1.duration }),
              let url = url(of: music), let asset = music.media?.assetID else {
            message = "Aggiungi prima una musica"
            return
        }
        run("Ricerca dei battiti") { [self] in
            let beats = try await audio.beats(for: url)
            guard !beats.isEmpty else { message = "Nessun ritmo riconoscibile in questo brano"; return }
            perform {
                $0.media[asset]?.beats = beats
                try $0.pulse(kind, on: id, beats: $0.allBeats, every: every, amount: amount)
            }
        }
    }

    // MARK: Bozze e versioni

    /// Da chiamare quando si lascia il montaggio: ricorda anche la posizione del cursore.
    public func suspend() async {
        engine.pause()
        cancelJob()
        var saved = project
        saved.playhead = engine.currentTime
        await store.scheduleSave(saved)
        await store.flushAll()
    }

    public func saveVersion(_ name: String) async {
        do {
            try await store.saveVersion(project, name: name)
            message = "Versione salvata"
        } catch { report(error) }
    }

    /// Si può annullare come qualunque modifica.
    public func restore(_ version: ProjectStore.Version) async {
        do {
            let old = try await store.version(version.id, of: project.id)
            selection = nil
            tool = nil
            perform { $0 = old }
        } catch { report(error) }
    }

    // MARK: Intonazione

    /// Crea un livello che mostra la nota cantata nella clip selezionata.
    public func addPitchOverlay(isolatingVoice: Bool) {
        guard let clip = selectedClip, let url = url(of: clip), let range = clip.media?.sourceRange else { return }
        run("Lettura delle note") { [self] in
            var file = url, temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            if isolatingVoice {
                // Con la musica sotto si leggerebbero gli strumenti.
                let clean = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
                temporary = clean
                try await VoiceProcessor().process(url, recipe: SoundRecipe(effect: .clean), to: clean)
                file = clean
            }
            let track = try await audio.pitch(for: file, span: range)
            // Dal tempo del file a quello della clip: vale con qualunque velocità.
            let step = 0.02, count = Int(clip.duration.seconds / step)
            let midi = (0..<max(count, 1)).map { i -> Float in
                guard let time = clip.sourceTime(atLocal: .init(seconds: Double(i) * step)) else { return 0 }
                let k = Int(((time - range.start).seconds / step).rounded())
                return track.indices.contains(k) ? track[k] : 0
            }
            guard midi.contains(where: { $0 > 0 }) else { message = "Nessuna nota riconoscibile in questa clip"; return }
            var style = TextStyle()
            style.size = 0.14
            style.design = .rounded
            style.strokeWidth = 0.06
            var text = TextContent(string: "Nota", style: style)
            text.pitch = PitchOverlay(step: step, midi: midi)
            var layer = Clip(content: .text(text), start: clip.start, duration: clip.duration)
            layer.transform.position = .init(Vec2(0, -0.3))
            perform { $0.place(layer, onKind: .text) }
            selection = layer.id
            tool = .text
        }
    }

    // MARK: Karaoke

    /// Istante del brano che si sta ascoltando, nel tempo del file.
    func musicTime(of clip: Clip) -> Double? {
        clip.sourceTime(atLocal: (engine.currentTime - clip.start).clamped(.zero, clip.duration))?.seconds
    }

    public func makeKaraoke(_ lines: [LyricLine], music: Clip) {
        let clips = Karaoke.clips(for: lines, music: music, style: Karaoke.style)
        guard !clips.isEmpty else { message = "Nessuna riga cade dentro questa musica"; return }
        perform { $0.replaceSubtitles(with: clips) }
        message = clips.count == 1 ? "Creata una riga di testo" : "Create \(clips.count) righe di testo"
    }

    // MARK: Soggetto

    /// Riempie il formato scelto tenendo la persona (o il punto d'interesse) al centro.
    public func reframeSelection() {
        guard let clip = selectedClip, let url = url(of: clip) else { return }
        let canvas = Double(project.canvas.width) / Double(project.canvas.height)
        run("Ricerca del soggetto") { [self] in
            let aspect = try await CompositionBuilder.displayAspect(of: url)
            let samples = try await SubjectAnalyzer().mainSubject(of: clip, url: url)
            perform { try $0.update(clip.id) { $0.reframe(samples, sourceAspect: aspect, canvasAspect: canvas) } }
        }
    }

    /// Il testo o lo sticker selezionato segue ciò che ha sotto, dall'istante corrente in poi.
    public func followSubject() {
        guard let layer = selectedClip else { return }
        let now = engine.currentTime.clamped(layer.start, layer.span.end)
        guard let main = project.tracks.first(where: \.isMagnetic)?.clips.last(where: { $0.span.contains(now) }),
              let asset = main.media.flatMap({ project.media[$0.assetID] }), asset.kind == .video, let url = url(of: main) else {
            message = "Porta il cursore dove il livello sta sopra un video"
            return
        }
        let canvas = Vec2(Double(project.canvas.width), Double(project.canvas.height))
        let position = layer.transform.position.value(at: now - layer.start)
        run("Inseguimento") { [self] in
            let aspect = try await CompositionBuilder.displayAspect(of: url)
            let target = Vec2(0.5 + position.x, 0.5 + position.y)
            guard let point = main.imagePoint(underCanvas: target, at: now, sourceAspect: aspect, canvasSize: canvas),
                  (0...1).contains(point.x), (0...1).contains(point.y) else { throw SubjectAnalyzer.AnalysisError.lost }
            let samples = try await SubjectAnalyzer().track(point, in: main, url: url, from: now - main.start)
            let path = samples.compactMap { s -> (time: MediaTime, point: Vec2)? in
                let time = main.start + s.time
                guard time <= layer.span.end else { return nil }
                return main.canvasPoint(ofImage: s.center, at: time, sourceAspect: aspect, canvasSize: canvas).map { (time, $0) }
            }
            perform { try $0.update(layer.id) { $0.follow(path) } }
        }
    }

    // MARK: Voce fuori campo

    public func toggleVoiceover() {
        if recorder.isRecording { finishVoiceover() } else { startVoiceover() }
    }

    private func startVoiceover() {
        let id = UUID(), folder = store.mediaFolder(project.id)
        let url = folder.appendingPathComponent("\(id.uuidString).m4a")
        let start = engine.currentTime
        Task {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await recorder.start(to: url)
                voiceover = (id, url, start)
                if engine.state == .ready, !engine.isPlaying, start < project.duration { engine.togglePlayback() }
            } catch {
                message = "Registrazione non avviata: consenti il microfono in Impostazioni"
            }
        }
    }

    private func finishVoiceover() {
        recorder.stop()
        engine.pause()
        guard let take = voiceover else { return }
        voiceover = nil
        Task {
            guard let asset = try? await MediaImporter.describe(take.url, id: take.id, name: "Voce", kind: .audio) else {
                message = "Registrazione vuota"
                return
            }
            let clip = Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: asset.duration))),
                            start: take.start, duration: asset.duration)
            perform { $0.media[asset.id] = asset; $0.place(clip, onKind: .audio) }
            selection = clip.id
        }
    }

    // MARK: Selezione, zoom, finestra visibile

    public func select(_ id: Clip.ID?) {
        selection = id
        junction = nil
        // Un pannello che non riguarda la nuova selezione si chiude da solo.
        if let tool, !tool.isAvailable(for: selectedClip) { self.tool = nil }
    }

    public func openTransition(_ id: Clip.ID) {
        selection = nil
        junction = id
        tool = .transition
    }

    public func setZoom(_ pointsPerSecond: Double) {
        layout = TimelineLayout(pointsPerSecond: pointsPerSecond)
        refreshWindow(force: true)
    }

    public func setViewportWidth(_ width: Double) {
        guard width > 0, abs(width - viewportWidth) > 0.5 else { return }
        viewportWidth = width
        refreshWindow(force: true)
    }

    /// La finestra copre 3 schermi e si ricalcola solo quando il cursore si allontana dal
    /// centro: durante la riproduzione le clip non vengono ridisegnate a ogni fotogramma.
    public func refreshWindow(force: Bool = false) {
        let screen = layout.time(atX: viewportWidth)
        let now = engine.currentTime
        let center = window.start + window.duration.scaled(by: 0.5)
        guard force || abs((now - center).ticks) > screen.scaled(by: 0.75).ticks else { return }
        let half = screen.scaled(by: 1.5)
        window = .init(from: now - half, to: now + half)
    }
}
