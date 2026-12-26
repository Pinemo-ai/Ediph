import AVFoundation
import EditorCore
import Foundation
import Observation

/// Riproduzione, scrubbing e aggiornamento dell'anteprima.
@MainActor
@Observable
public final class PlaybackEngine {
    public enum State: Equatable, Sendable {
        case empty, building, ready
        case failed(String)
    }

    public private(set) var state = State.empty
    public private(set) var currentTime = MediaTime.zero
    public private(set) var isPlaying = false
    @ObservationIgnored public let player = AVPlayer()

    /// Lato lungo dell'anteprima, in pixel.
    @ObservationIgnored public var previewDimension = 1280.0

    @ObservationIgnored private let builder: CompositionBuilder
    @ObservationIgnored private var built: (key: Int, timeline: BuiltTimeline)?
    @ObservationIgnored private var project: Project?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSeek: (time: MediaTime, exact: Bool)?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObserver: NSKeyValueObservation?

    public init(mediaRoot: URL) {
        builder = CompositionBuilder(mediaRoot: mediaRoot, usesProxies: true)
        player.actionAtItemEnd = .pause
        // 60 Hz: il playhead scorre fluido. Il motore vive quanto l'editor, che possiede il player.
        _ = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.isSeeking else { return }
                self.currentTime = MediaTime(time)
            }
        }
        observers.append(player.observe(\.timeControlStatus) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in self?.isPlaying = playing }
        })
    }

    // MARK: Aggiornamento

    /// Da chiamare a ogni modifica del progetto. Sceglie la strada più economica.
    public func update(_ project: Project) {
        self.project = project
        guard project.duration > .zero else {
            buildTask?.cancel()
            player.replaceCurrentItem(with: nil)
            built = nil
            state = .empty
            currentTime = .zero
            return
        }
        let key = project.structureKey
        if let built, built.key == key, let item = player.currentItem {
            // Solo parametri (colore, posizione, volume): il player non si interrompe.
            buildTask?.cancel()
            apply(built.timeline, project, to: item)
            if !isPlaying { seek(to: currentTime, exact: true) }     // ridisegna il fermo immagine
            return
        }
        buildTask?.cancel()
        buildTask = Task { [builder] in
            // Più modifiche ravvicinate (trascinamenti) producono una sola ricostruzione.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            if built == nil { state = .building }
            do {
                let timeline = try await builder.build(project)
                guard !Task.isCancelled else { return }
                install(timeline, key: key, project: project)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                // Il testo di sistema è generico: si mostra anche il dettaglio.
                state = .failed("Montaggio non riuscito: \(error)")
            }
        }
    }

    private func apply(_ timeline: BuiltTimeline, _ project: Project, to item: AVPlayerItem) {
        item.videoComposition = timeline.videoComposition(for: project, maxDimension: previewDimension)
        item.audioMix = timeline.audioMix(for: project)
    }

    private func install(_ timeline: BuiltTimeline, key: Int, project: Project) {
        let wasPlaying = isPlaying
        let item = AVPlayerItem(asset: timeline.composition)
        apply(timeline, project, to: item)
        itemObserver = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            let error = item.error as NSError?
            Task { @MainActor in self?.itemChanged(status, error) }
        }
        built = (key, timeline)
        player.replaceCurrentItem(with: item)
        seek(to: min(currentTime, project.duration), exact: true)
        if wasPlaying { player.play() }
    }

    private func itemChanged(_ status: AVPlayerItem.Status, _ error: NSError?) {
        switch status {
        case .readyToPlay:
            state = .ready
        case .failed:
            let underlying = (error?.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            // Regressione segnalata con Xcode 27 / iOS 27 (forum Apple, thread 837179).
            state = .failed(underlying == -12784
                ? "Il sistema rifiuta la composizione video (-12784). Vedi README, sezione iOS 27."
                : error?.localizedDescription ?? "Riproduzione non riuscita")
        default:
            break
        }
    }

    // MARK: Trasporto

    public func togglePlayback() {
        guard let project, state == .ready else { return }
        if isPlaying {
            player.pause()
        } else {
            if currentTime >= project.duration - project.canvas.frameRate.frameDuration {
                seek(to: .zero, exact: true)
            }
            player.play()
        }
    }

    public func pause() { player.pause() }

    /// Scrubbing: `exact: false` mentre il dito si muove, `true` quando si ferma.
    public func seek(to time: MediaTime, exact: Bool) {
        let target = time.clamped(.zero, project?.duration ?? .zero)
        currentTime = target
        pendingSeek = (target, exact)
        guard !isSeeking else { return }        // la richiesta in corso prenderà l'ultima posizione
        isSeeking = true
        Task {
            while let next = pendingSeek {
                pendingSeek = nil
                let tolerance = next.exact ? CMTime.zero : CMTime(value: 1, timescale: 10)
                _ = await player.seek(to: next.time.cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance)
            }
            isSeeking = false
        }
    }
}
