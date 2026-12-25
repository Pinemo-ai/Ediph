import EditorCore
import Foundation
import Observation
import RenderEngine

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

    @ObservationIgnored public let engine: PlaybackEngine
    @ObservationIgnored public let store: ProjectStore
    @ObservationIgnored private var history: History<Project>
    @ObservationIgnored private var interactionBase: Project?
    @ObservationIgnored private var viewportWidth = 390.0

    public init(project: Project, store: ProjectStore) {
        self.project = project
        self.store = store
        history = History(project)
        engine = PlaybackEngine(mediaRoot: store.folder(project.id))
        engine.update(project)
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
        if let selection, next.clip(selection) == nil { self.selection = nil }
        engine.update(next)
        Task { [store] in await store.scheduleSave(next) }
    }

    public func undo() { history.undo(); show(history.present) }
    public func redo() { history.redo(); show(history.present) }

    private func report(_ error: any Error) {
        message = switch error as? EditError {
        case .trackLocked: "La traccia è bloccata"
        case .outsideClip: "Porta il cursore sopra la clip"
        case .noAudio: "Questa clip non ha audio da separare"
        case .incompatibleTrack: "Operazione non disponibile su questa clip"
        case .clipNotFound: "Clip non trovata"
        case nil: error.localizedDescription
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
        if let created { selection = created }
    }

    public func deleteSelection() {
        guard let selection else { return }
        perform { try $0.rippleDelete(selection) }
    }

    public func detachAudio() {
        guard let selection else { return }
        perform { try $0.detachAudio(selection) }
    }

    public func setSpeed(_ curve: SpeedCurve) {
        guard let selection else { return }
        perform { try $0.setSpeed(curve, for: selection) }
    }

    public func setTransition(_ kind: Transition.Kind?) {
        guard let selection else { return }
        perform {
            try $0.setTransition(kind.map { Transition(kind: $0, duration: .init(seconds: 0.6)) }, into: selection)
        }
    }

    /// Scrive un parametro del colore, con keyframe se il parametro è già animato.
    public func setGrade(_ key: String, _ value: Double) {
        guard let selection else { return }
        let now = engine.currentTime
        updateInteraction { project in
            try project.update(selection) { clip in
                let i = clip.effects.firstIndex { $0.kind == .colorGrade } ?? {
                    clip.effects.append(Effect(kind: .colorGrade))
                    return clip.effects.count - 1
                }()
                var parameter = clip.effects[i].parameters[key] ?? Animatable(value)
                parameter.set(value, at: now - clip.start)
                clip.effects[i].parameters[key] = parameter
            }
        }
    }

    /// Aggiunge un file già copiato nella cartella `media` del progetto.
    public func append(_ asset: MediaAsset) {
        perform { project in
            project.media[asset.id] = asset
            let clip = Clip(content: .media(.init(assetID: asset.id,
                                                  sourceRange: .init(start: .zero, duration: asset.duration))),
                            duration: asset.duration)
            if asset.kind == .audio {
                project.place(clip, onKind: .audio)
            } else {
                project.appendToMain(clip)
            }
        }
    }

    // MARK: Selezione, zoom, finestra visibile

    public func select(_ id: Clip.ID?) { selection = id }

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
