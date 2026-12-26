import AVFoundation
import EditorCore
import Foundation

/// Risultato pronto per player ed export. Gli oggetti sono copie immutabili.
public struct BuiltTimeline: @unchecked Sendable {
    public let composition: AVComposition
    public let sources: [Clip.ID: VideoSource]
    let audioTracks: [Clip.ID: CMPersistentTrackID]
    let root: URL
}

public enum BuildError: Error, Sendable {
    case unknownMedia(UUID)
    case missingTrack(String)
    case insertion(String)
}

/// Traduce il progetto in `AVMutableComposition`. È un actor perché tiene in cache gli
/// asset aperti: aprire un file 4K costa decine di millisecondi, riusarlo quasi nulla.
public actor CompositionBuilder {
    private struct Opened {
        /// `AVAssetTrack.asset` è un riferimento debole: se l'asset viene liberato,
        /// `insertTimeRange` fallisce con -11800 / -12780. Va tenuto vivo qui.
        let asset: AVURLAsset
        var video: AVAssetTrack?
        var audio: AVAssetTrack?
        var size = Vec2.zero
        var preferred = Affine.identity
    }
    private var cache: [URL: Opened] = [:]
    private let mediaRoot: URL

    private let usesProxies: Bool

    /// `mediaRoot`: cartella del progetto, a cui sono relativi i percorsi dei file.
    /// `usesProxies`: legge le copie leggere, se ci sono. Solo per l'anteprima.
    public init(mediaRoot: URL, usesProxies: Bool = false) {
        self.mediaRoot = mediaRoot
        self.usesProxies = usesProxies
    }

    private func asset(of clip: Clip, in project: Project) throws -> MediaAsset {
        guard let id = clip.media?.assetID, let asset = project.media[id] else { throw BuildError.unknownMedia(clip.id) }
        return asset
    }

    /// Le copie generate possono mancare (spazio liberato, progetto copiato): l'originale basta sempre.
    private func openVideo(_ clip: Clip, in project: Project) async throws -> (file: Opened, offset: MediaTime) {
        let files = clip.videoFiles(in: try asset(of: clip, in: project), usesProxies: usesProxies)
        for file in files.dropLast() where FileManager.default.fileExists(atPath: mediaRoot.appendingPathComponent(file.path).path) {
            if let opened = try? await open(file.path), opened.video != nil { return (opened, file.offset) }
        }
        return (try await open(files[files.count - 1].path), .zero)
    }

    private func open(_ path: String) async throws -> Opened {
        let url = mediaRoot.appendingPathComponent(path)
        if let hit = cache[url] { return hit }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var opened = Opened(asset: asset)
        opened.audio = try await asset.loadTracks(withMediaType: .audio).first
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let (size, t) = try await video.load(.naturalSize, .preferredTransform)
            opened.video = video
            opened.size = Vec2(Double(size.width), Double(size.height))
            opened.preferred = Affine(a: Double(t.a), b: Double(t.b), c: Double(t.c),
                                      d: Double(t.d), tx: Double(t.tx), ty: Double(t.ty))
        }
        cache[url] = opened
        return opened
    }

    public func build(_ project: Project) async throws -> BuiltTimeline {
        let composition = AVMutableComposition()
        var sources: [Clip.ID: VideoSource] = [:]
        var audioTracks: [Clip.ID: CMPersistentTrackID] = [:]

        func isPlayable(_ clip: Clip) -> Bool {
            guard let id = clip.media?.assetID, let kind = project.media[id]?.kind else { return false }
            return kind != .image       // le immagini diventeranno texture, senza decodificatore
        }

        // Video: una traccia di composizione per ogni livello davvero simultaneo.
        let videoClips = project.tracks.filter { $0.kind != .audio && !$0.isHidden }
            .flatMap(\.clips).filter(isPlayable)
        let videoLanes = LaneAllocator.allocate(videoClips)
        var lanes: [Int: AVMutableCompositionTrack] = [:]
        for clip in videoClips.sorted(by: { $0.start < $1.start }) {
            try Task.checkCancellation()
            let (opened, offset) = try await openVideo(clip, in: project)
            guard let source = opened.video, let lane = videoLanes[clip.id] else {
                throw BuildError.missingTrack("video")
            }
            let track = try lanes[lane] ?? Self.addTrack(.video, to: composition)
            lanes[lane] = track
            try Self.insert(clip, from: source, offset: offset, into: track)
            sources[clip.id] = VideoSource(trackID: track.trackID, size: opened.size, preferred: opened.preferred)
        }

        // Audio: tracce audio più quello incorporato nei video, se non è stato separato.
        let audioClips = project.tracks.filter { !$0.isMuted }.flatMap(\.clips).filter { clip in
            guard isPlayable(clip), let m = clip.media else { return false }
            return !m.audioDetached && project.media[m.assetID]?.hasAudio == true
        }
        let audioLanes = LaneAllocator.allocate(audioClips)
        lanes.removeAll()
        for clip in audioClips.sorted(by: { $0.start < $1.start }) {
            try Task.checkCancellation()
            guard let source = try await open(asset(of: clip, in: project).relativePath).audio, let lane = audioLanes[clip.id] else { continue }
            let track = try lanes[lane] ?? Self.addTrack(.audio, to: composition)
            lanes[lane] = track
            try Self.insert(clip, from: source, into: track)
            audioTracks[clip.id] = track.trackID
        }

        // Testi e immagini oltre la fine dei video, o senza alcun video: serve comunque una
        // traccia che scorra, altrimenti il player si ferma prima. Un secondo nero, allungato.
        if composition.duration < project.duration.cmTime || sources.isEmpty {
            let blank = try await BlankVideo.shared.asset()
            guard let source = try await blank.loadTracks(withMediaType: .video).first else {
                throw BuildError.missingTrack("riempimento")
            }
            let track = try Self.addTrack(.video, to: composition)
            let second = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))
            try track.insertTimeRange(second, of: source, at: .zero)
            track.scaleTimeRange(second, toDuration: project.duration.cmTime)
            withExtendedLifetime(blank) {}
        }

        guard let frozen = composition.copy() as? AVComposition else {
            throw BuildError.missingTrack("composition")
        }
        return BuiltTimeline(composition: frozen, sources: sources, audioTracks: audioTracks, root: mediaRoot)
    }

    private static func addTrack(_ type: AVMediaType, to c: AVMutableComposition) throws -> AVMutableCompositionTrack {
        guard let track = c.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw BuildError.missingTrack(type.rawValue)
        }
        return track
    }

    /// Le clip arrivano in ordine di tempo: `scaleTimeRange` tocca solo l'ultimo tratto inserito.
    private static func insert(_ clip: Clip, from source: AVAssetTrack, offset: MediaTime = .zero, into track: AVMutableCompositionTrack) throws {
        for part in clip.speedSegments() {
            let at = part.target.start.cmTime
            do {
                let range = TimeSpan(start: part.source.start - offset, duration: part.source.duration)
                try track.insertTimeRange(range.cmTimeRange, of: source, at: at)
            } catch {
                throw BuildError.insertion("\(source.mediaType.rawValue), sorgente da \(part.source.start.seconds) s "
                    + "per \(part.source.duration.seconds) s, a \(part.target.start.seconds) s: \(error)")
            }
            if part.source.duration != part.target.duration {
                track.scaleTimeRange(CMTimeRange(start: at, duration: part.source.duration.cmTime),
                                     toDuration: part.target.duration.cmTime)
            }
        }
    }
}

extension BuiltTimeline {
    /// Economico: si può rifare a ogni movimento di uno slider.
    /// `maxDimension` limita l'anteprima; `shortSide` impone la risoluzione dell'export.
    public func videoComposition(for project: Project, maxDimension: Double? = nil, shortSide: Double? = nil,
                                 frameRate: FrameRate? = nil) -> AVVideoComposition {
        let width = Double(project.canvas.width), height = Double(project.canvas.height)
        let k = shortSide.map { $0 / min(width, height) } ?? min(1, (maxDimension ?? .infinity) / max(width, height))
        // Dimensioni pari: richiesto dagli encoder 4:2:0.
        func even(_ v: Double) -> Double { max(2, (v * k / 2).rounded() * 2) }
        let size = Vec2(even(width), even(height))

        var segments = project.renderSegments()
        // Per arrotondamento la composizione può durare qualche flick in più del progetto.
        if let last = segments.last {
            let end = max(last.span.end, MediaTime(composition.duration))
            segments[segments.count - 1].span = .init(from: last.span.start, to: end)
        }

        // Sostituisce AVMutableVideoComposition, deprecata da iOS 26.
        let c = AVVideoComposition.Configuration(
            animationTool: nil,
            colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
            colorTransferFunction: AVVideoTransferFunction_ITU_R_709_2,
            colorYCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
            customVideoCompositorClass: EditorCompositor.self,
            frameDuration: (frameRate ?? project.canvas.frameRate).frameDuration.cmTime,
            instructions: segments.map { EditorInstruction(segment: $0, sources: sources, canvasSize: size, root: root, media: project.media) },
            outputBufferDescription: nil,
            renderScale: 1,
            renderSize: CGSize(width: size.x, height: size.y),
            sourceSampleDataTrackIDs: [],
            sourceTrackIDForFrameTiming: kCMPersistentTrackID_Invalid,
            spatialVideoConfigurations: [])
        return AVVideoComposition(configuration: c)
    }

    public func audioMix(for project: Project) -> AVAudioMix {
        var parameters: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        // Dissolvenza in uscita: dura quanto la transizione d'ingresso della clip seguente.
        var fadeOut: [Clip.ID: MediaTime] = [:]
        for track in project.tracks {
            for (a, b) in zip(track.clips, track.clips.dropFirst()) { fadeOut[a.id] = b.transitionIn?.duration }
        }
        // In ordine di tempo: serve a sapere dove finisce la clip precedente sulla stessa traccia.
        var previousEnd: [CMPersistentTrackID: MediaTime] = [:]
        for clip in project.tracks.flatMap(\.clips).sorted(by: { $0.start < $1.start }) {
            guard let id = audioTracks[clip.id], let track = composition.track(withTrackID: id) else { continue }
            let p = parameters[id] ?? AVMutableAudioMixInputParameters(track: track)
            p.audioTimePitchAlgorithm = .spectral       // la voce accelerata resta naturale
            // Fuori dalle rampe il volume vale 1: senza questo, una clip che entra in dissolvenza
            // suona a pieno volume per qualche millisecondo (un colpo udibile).
            let end = previousEnd[id] ?? .zero
            if clip.start > end, let first = clip.volumeRamps(fadeOut: fadeOut[clip.id] ?? .zero).first {
                p.setVolume(Float(first.from), at: end.cmTime)
            }
            previousEnd[id] = clip.span.end
            for ramp in clip.volumeRamps(fadeOut: fadeOut[clip.id] ?? .zero) {
                p.setVolumeRamp(fromStartVolume: Float(ramp.from), toEndVolume: Float(ramp.to),
                                timeRange: ramp.span.cmTimeRange)
            }
            parameters[id] = p
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = Array(parameters.values)
        return mix
    }
}
