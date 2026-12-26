import Foundation

/// File da cui leggere le immagini di una clip, e istante del file originale a cui corrisponde il suo inizio.
public struct VideoFile: Hashable, Sendable {
    public var path: String
    public var offset: MediaTime
}

extension Clip {
    /// File possibili dal preferito all'originale: se uno manca sul disco si passa al successivo.
    public func videoFiles(in asset: MediaAsset, usesProxies: Bool) -> [VideoFile] {
        var files: [VideoFile] = []
        // Se la clip è stata allungata oltre il tratto elaborato, quel file non basta più.
        if let range = media?.sourceRange {
            for file in [media?.smooth, media?.enhanced].compactMap({ $0 }) where file.span.start <= range.start && file.span.end >= range.end {
                files.append(.init(path: file.relativePath, offset: file.span.start))
            }
        }
        if usesProxies, let proxy = asset.proxyPath { files.append(.init(path: proxy, offset: .zero)) }
        files.append(.init(path: asset.relativePath, offset: .zero))
        return files
    }

    /// Istanti del file sorgente mostrati dai fotogrammi del montaggio, in ordine.
    ///
    /// Segue gli stessi tratti lineari con cui la composizione approssima la curva di velocità:
    /// un fotogramma generato qui cade esattamente dove il player lo cercherà.
    public func displayedSourceTimes(at rate: FrameRate) -> [MediaTime] {
        let step = rate.frameDuration.ticks
        var result: [MediaTime] = []
        for part in speedSegments() where part.target.duration > .zero {
            let k = Double(part.source.duration.ticks) / Double(part.target.duration.ticks)
            var frame = (part.target.start.ticks + step - 1) / step
            while frame * step < part.target.end.ticks {
                let time = part.source.start + (MediaTime(ticks: frame * step) - part.target.start).scaled(by: k)
                if result.last.map({ time > $0 }) ?? true { result.append(time) }
                frame += 1
            }
        }
        return result
    }
}

/// Dove inserire i fotogrammi generati tra due fotogrammi reali.
public enum InBetween {
    public struct Frame: Hashable, Sendable {
        /// Posizione tra i due fotogrammi reali, 0...1.
        public var phase: Double
        /// Istante con cui va scritto nel file.
        public var time: MediaTime
    }

    /// `wanted`: istanti mostrati dal montaggio, ordinati. Dove la clip non è rallentata non
    /// serve nulla: il fotogramma reale va già bene e nessun calcolo va sprecato.
    public static func frames(from a: MediaTime, to b: MediaTime, wanted: [MediaTime]) -> [Frame] {
        guard b > a else { return [] }
        // Bisezione: le richieste possono essere migliaia.
        var low = 0, high = wanted.count
        while low < high {
            let mid = (low + high) / 2
            if wanted[mid] < a { low = mid + 1 } else { high = mid }
        }
        let first = low
        while low < wanted.count, wanted[low] < b { low += 1 }
        guard low > first else { return [] }
        let inside = wanted[first..<low]
        // Passo tra i fotogrammi mostrati qui intorno: se è almeno quello della ripresa, la clip
        // non è rallentata in questo punto e il ritmo naturale va lasciato com'è.
        let spacing: MediaTime
        if first + 1 < wanted.count { spacing = wanted[first + 1] - wanted[first] }
        else if first > 0 { spacing = wanted[first] - wanted[first - 1] }
        else { return [] }
        guard spacing < (b - a).scaled(by: 0.98) else { return [] }
        let length = Double((b - a).ticks)
        // Scritti un po' in anticipo: un arrotondamento non deve far riapparire quello precedente.
        let early = spacing.scaled(by: 0.25)
        var last = a
        return inside.compactMap { t in
            let phase = Double((t - a).ticks) / length
            guard phase > 0.04 else { return nil }          // coincide con il fotogramma reale
            let time = max(last + .init(seconds: 0.0005), t - early)
            guard time < b else { return nil }
            last = time
            return .init(phase: phase, time: time)
        }
    }
}

extension Project {
    /// File dell'app (copie leggere, rallentatore) citati dal progetto.
    public var derivedPaths: Set<String> {
        var paths = Set(media.values.compactMap(\.proxyPath))
        for clip in tracks.flatMap(\.clips) {
            for file in [clip.media?.smooth, clip.media?.enhanced].compactMap({ $0 }) { paths.insert(file.relativePath) }
        }
        return paths
    }
}

extension ProjectStore {
    /// I file che si possono rigenerare hanno questo prefisso: solo quelli vengono eliminati da soli.
    public static let derivedPrefix = "derivato-"

    public nonisolated static func derivedPath(_ id: UUID = UUID()) -> String {
        "media/\(derivedPrefix)\(id.uuidString).mov"
    }

    /// Libera lo spazio dei file generati che nessuna clip usa più. Da chiamare all'apertura
    /// del progetto, quando la cronologia è vuota e nessun annullamento può richiamarli.
    public func removeUnusedDerived(of project: Project) {
        let used = project.derivedPaths.union(derivedPathsInVersions(project.id)), fm = FileManager.default
        let folder = mediaFolder(project.id)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix(Self.derivedPrefix) && !used.contains("media/" + name) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
