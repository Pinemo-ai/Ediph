import EditorCore
import Foundation
import Observation
import RenderEngine

public enum Tool: String, Identifiable, CaseIterable, Sendable {
    case text, stickers, audio, speed, color, effects, mask, transition, subtitles, format, tracks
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
        }
    }

    func isAvailable(for clip: Clip?) -> Bool {
        switch self {
        case .stickers, .subtitles, .format, .tracks: return true
        case .transition: return false
        case .text: if case .text = clip?.content { return true } else { return false }
        case .audio, .speed: return clip?.media != nil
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
            perform { $0.replaceSubtitles(with: clips) }
        }
    }

    /// Applica un trattamento alla voce, o torna all'originale con nil. Un file già elaborato si riusa.
    public func setVoiceEffect(_ effect: VoiceEffect?) {
        guard let id = selection, let assetID = selectedClip?.media?.assetID, let current = project.media[assetID] else { return }
        guard current.voiceEffect != effect else { return }
        guard let effect else {
            perform { try $0.restoreOriginalAudio(id) }
            return
        }
        let originalID = current.originalID ?? assetID
        if let ready = project.media.values.first(where: { $0.originalID == originalID && $0.voiceEffect == effect }) {
            applyProcessed(ready, to: id)
            return
        }
        guard let original = project.media[originalID] else { return }
        let folder = store.folder(project.id)
        run("Elaborazione della voce") { [self] in
            let newID = UUID(), path = "media/\(newID.uuidString).m4a"
            try await VoiceProcessor().process(folder.appendingPathComponent(original.relativePath), effect: effect,
                                               to: folder.appendingPathComponent(path))
            var asset = MediaAsset(id: newID, kind: .audio, name: original.name, relativePath: path,
                                   duration: original.duration, hasAudio: true)
            asset.originalID = originalID
            asset.voiceEffect = effect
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
