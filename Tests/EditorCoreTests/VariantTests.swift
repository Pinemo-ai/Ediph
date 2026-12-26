import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct VariantTests {
    private func slow(_ speed: SpeedCurve, start: Double = 0) -> (Project, Clip, MediaAsset) {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "media/v.mov", duration: s(20), hasAudio: true)
        p.media[v.id] = v
        let clip = Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: s(5), duration: s(2)))),
                        start: s(start), duration: s(2))
        p.appendToMain(clip)
        try! p.setSpeed(speed, for: clip.id)
        return (p, p.clip(clip.id)!, v)
    }

    /// Simula il player: per ogni fotogramma del montaggio prende l'ultimo del file già passato.
    private func shown(_ clip: Clip, sourceRate: Int64, rate: FrameRate) -> (images: [Double], wanted: [Double]) {
        let wanted = clip.displayedSourceTimes(at: rate), range = clip.media!.sourceRange
        let step = FrameRate(sourceRate).frameDuration
        var file: [(time: MediaTime, image: Double)] = []
        var t = range.start
        while t < range.end {
            let next = t + step
            file.append((t, t.seconds))
            for f in InBetween.frames(from: t, to: next, wanted: wanted) {
                file.append((f.time, t.seconds + f.phase * step.seconds))
            }
            t = next
        }
        #expect(zip(file, file.dropFirst()).allSatisfy { $0.time < $1.time })
        return (wanted.map { w in file.last { $0.time <= w }!.image }, wanted.map(\.seconds))
    }

    @Test(arguments: [0.1, 0.2, 0.25, 0.37, 0.5, 0.7, 0.9]) func constantSlowMotionIsExact(speed: Double) {
        let (_, clip, _) = slow(.constant(speed))
        let (images, wanted) = shown(clip, sourceRate: 30, rate: .fps30)
        // Ogni immagine mostra l'istante richiesto, salvo il 4% di intervallo lasciato al fotogramma reale.
        for (a, b) in zip(images, wanted) { #expect(abs(a - b) < 0.05 / 30) }
    }

    @Test func rampOnlyFillsSlowParts() {
        let (_, clip, _) = slow(SpeedCurve(points: [.init(0, 5), .init(0.3, 0.3), .init(0.7, 0.3), .init(1, 5)]))
        let (images, _) = shown(clip, sourceRate: 30, rate: .fps30)
        #expect(zip(images, images.dropFirst()).allSatisfy { $0 < $1 })       // mai un'immagine ripetuta
        let wanted = clip.displayedSourceTimes(at: .fps30)
        #expect(InBetween.frames(from: s(5), to: s(5.0333), wanted: wanted).isEmpty)
    }

    @Test func normalSpeedNeedsNothing() {
        let (_, clip, _) = slow(.normal)
        let wanted = clip.displayedSourceTimes(at: .fps30)
        #expect(wanted.count == 60)
        for i in 0..<60 {
            #expect(InBetween.frames(from: s(5 + Double(i) / 30), to: s(5 + Double(i + 1) / 30), wanted: wanted).isEmpty)
        }
    }

    @Test func fileChoiceFollowsTheEdit() throws {
        var (p, clip, asset) = slow(.constant(0.5))
        asset.proxyPath = "media/derivato-p.mov"
        p.media[asset.id] = asset
        try p.update(clip.id) {
            var m = $0.media!
            m.smooth = .init(relativePath: "media/derivato-s.mov", span: m.sourceRange)
            $0.content = .media(m)
        }
        clip = p.clip(clip.id)!
        #expect(clip.videoFiles(in: asset, usesProxies: true).map(\.path) == ["media/derivato-s.mov", "media/derivato-p.mov", "media/v.mov"])
        #expect(clip.videoFiles(in: asset, usesProxies: false).first == .init(path: "media/derivato-s.mov", offset: s(5)))
        #expect(p.derivedPaths == ["media/derivato-s.mov", "media/derivato-p.mov"])
        // Dopo un taglio le due metà restano fluide; allungando oltre il tratto si torna all'originale.
        let (left, right) = try clip.split(atLocal: s(1))
        #expect(left.media?.smooth != nil && right.videoFiles(in: asset, usesProxies: false).count == 2)
        let longer = clip.trimmingEnd(by: s(1), assetDuration: s(20), minimum: s(0.1))
        #expect(longer.videoFiles(in: asset, usesProxies: false).map(\.path) == ["media/v.mov"])
        // Cambiare velocità scarta i fotogrammi generati.
        try p.setSpeed(.constant(0.25), for: clip.id)
        #expect(p.clip(clip.id)?.media?.smooth == nil)
    }

    @Test func cleanupTouchesOnlyUnusedDerivedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var (p, _, asset) = slow(.normal)
        asset.proxyPath = "media/derivato-usato.mov"
        p.media[asset.id] = asset
        try await store.save(p)
        let folder = store.mediaFolder(p.id)
        for name in ["v.mov", "altro.mov", "derivato-usato.mov", "derivato-vecchio.mov"] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        await store.removeUnusedDerived(of: p)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["v.mov", "altro.mov", "derivato-usato.mov"])
    }
}
