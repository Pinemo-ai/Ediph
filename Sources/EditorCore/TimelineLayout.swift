#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Geometria della timeline: tempo <-> punti, rettangoli, hit test. Nessuna dipendenza da
/// UIKit, così le gesture si riducono a "dove ho toccato?" e la risposta è testabile.
public struct TimelineLayout: Hashable, Sendable {
    public static let zoomRange: ClosedRange<Double> = 4...1200     // punti per secondo

    public var pointsPerSecond: Double
    public var mainHeight = 64.0
    public var otherHeight = 40.0
    public var spacing = 6.0
    public var handleWidth = 20.0

    public init(pointsPerSecond: Double = 80) {
        self.pointsPerSecond = min(max(pointsPerSecond, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    public func x(_ time: MediaTime) -> Double { time.seconds * pointsPerSecond }
    public func time(atX x: Double) -> MediaTime { .init(seconds: x / pointsPerSecond) }

    /// Righe sullo schermo: livelli in alto, principale sotto, audio in fondo.
    public func displayOrder(_ project: Project) -> [Int] {
        let video = project.tracks.indices.filter { project.tracks[$0].kind != .audio }
        let audio = project.tracks.indices.filter { project.tracks[$0].kind == .audio }
        return video.reversed() + audio
    }

    public func height(_ track: Track) -> Double { track.isMagnetic ? mainHeight : otherHeight }

    public func rowY(trackIndex: Int, in project: Project) -> Double {
        var y = 0.0
        for i in displayOrder(project) {
            if i == trackIndex { return y }
            y += height(project.tracks[i]) + spacing
        }
        return y
    }

    public func contentHeight(_ project: Project) -> Double {
        project.tracks.reduce(0) { $0 + height($1) + spacing }
    }

    public func frame(of clip: Clip, trackIndex: Int, in project: Project) -> CGRect {
        let track = project.tracks[trackIndex]
        var start = x(clip.start), end = x(clip.span.end)
        if track.isMagnetic, let i = track.clips.firstIndex(where: { $0.id == clip.id }) {
            // Le clip in transizione si sovrappongono nel tempo; sullo schermo si incontrano a metà.
            if let t = clip.transitionIn { start += x(t.duration) / 2 }
            if i + 1 < track.clips.count, let t = track.clips[i + 1].transitionIn { end -= x(t.duration) / 2 }
        }
        return CGRect(x: start, y: rowY(trackIndex: trackIndex, in: project),
                      width: max(end - start, 1), height: height(track))
    }

    /// Punti d'incontro tra le clip principali: lì si tocca per scegliere la transizione.
    public func junctions(in project: Project) -> [(id: Clip.ID, x: Double, hasTransition: Bool)] {
        guard let t = project.tracks.firstIndex(where: \.isMagnetic) else { return [] }
        return project.tracks[t].clips.dropFirst().map {
            ($0.id, frame(of: $0, trackIndex: t, in: project).minX, $0.transitionIn != nil)
        }
    }

    // MARK: Hit test

    public enum Hit: Hashable, Sendable {
        case clip(Clip.ID), trimStart(Clip.ID), trimEnd(Clip.ID), junction(Clip.ID), empty
    }

    /// Le maniglie esistono solo sulla clip selezionata e sporgono all'esterno,
    /// così restano afferrabili anche quando la clip è larga pochi punti.
    public func hitTest(_ point: CGPoint, in project: Project, selection: Clip.ID?) -> Hit {
        if let selection, let p = project.path(of: selection) {
            let f = frame(of: project.tracks[p.track].clips[p.clip], trackIndex: p.track, in: project)
            if point.y >= f.minY, point.y <= f.maxY {
                let inner = min(handleWidth / 2, f.width / 4)
                if point.x >= f.minX - handleWidth, point.x <= f.minX + inner { return .trimStart(selection) }
                if point.x >= f.maxX - inner, point.x <= f.maxX + handleWidth { return .trimEnd(selection) }
            }
        }
        if let main = project.tracks.firstIndex(where: \.isMagnetic) {
            let y = rowY(trackIndex: main, in: project) + mainHeight / 2
            if abs(point.y - y) <= 14,
               let j = junctions(in: project).min(by: { abs($0.x - point.x) < abs($1.x - point.x) }), abs(j.x - point.x) <= 14 {
                return .junction(j.id)
            }
        }
        for (t, track) in project.tracks.enumerated() {
            for clip in track.clips.reversed() where frame(of: clip, trackIndex: t, in: project).contains(point) {
                return .clip(clip.id)
            }
        }
        return .empty
    }

    // MARK: Aggancio magnetico

    /// Bordi delle altre clip, inizio e playhead.
    public func snapTargets(in project: Project, excluding: Set<Clip.ID>, playhead: MediaTime) -> [MediaTime] {
        var targets: Set<MediaTime> = [.zero, playhead]
        for clip in project.tracks.flatMap(\.clips) where !excluding.contains(clip.id) {
            targets.insert(clip.start)
            targets.insert(clip.span.end)
            // Battiti della musica (solo a velocità normale, dove la conversione è diretta).
            if let m = clip.media, clip.speed.isNormal, let beats = project.media[m.assetID]?.beats {
                for beat in beats where m.sourceRange.contains(beat) {
                    targets.insert(clip.start + beat - m.sourceRange.start)
                }
            }
        }
        return targets.sorted()
    }

    /// Restituisce lo scarto da aggiungere perché uno dei bordi coincida con un bersaglio.
    /// La tolleranza è in punti: ingrandendo si guadagna precisione.
    public func snapDelta(edges: [MediaTime], targets: [MediaTime], tolerance: Double = 10) -> MediaTime? {
        let limit = time(atX: tolerance)
        var best: MediaTime?
        for edge in edges {
            for target in targets {
                let d = target - edge
                if abs(d.ticks) <= limit.ticks, best.map({ abs(d.ticks) < abs($0.ticks) }) ?? true { best = d }
            }
        }
        return best
    }

    // MARK: Righello

    /// Passo "tondo" (1, 2, 5, 10... secondi, o frazioni) con almeno `minimum` punti di distanza.
    public func rulerStep(minimum: Double = 64) -> Double {
        let steps = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        return steps.first { $0 * pointsPerSecond >= minimum } ?? 3600
    }
}
