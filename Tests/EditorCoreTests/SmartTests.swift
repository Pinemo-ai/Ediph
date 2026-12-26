#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct SmartEditingTests {
    private func sample(_ durations: [Double] = [4, 4, 4]) -> (Project, [Clip.ID], Clip.ID) {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "v", duration: s(20), hasAudio: true)
        var m = MediaAsset(kind: .audio, name: "m", relativePath: "m", duration: s(60), hasAudio: true)
        m.beats = (0..<120).map { s(Double($0) * 0.5) }
        p.media[v.id] = v
        p.media[m.id] = m
        let clips = durations.map { d in
            Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: s(5), duration: s(d)))), duration: s(d))
        }
        clips.forEach { p.appendToMain($0) }
        let music = Clip(content: .media(.init(assetID: m.id, sourceRange: .init(start: s(1), duration: s(30)))), duration: s(30))
        p.place(music, onKind: .audio)
        return (p, clips.map(\.id), music.id)
    }

    @Test func cutsLandOnBeats() throws {
        var (p, id, music) = sample()
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        let audio = try p.detachAudio(id[1])
        try p.cutToBeats(of: music, every: 4)
        let beats = Set(p.beats(of: music).map(\.ticks))
        for clip in p.tracks[0].clips {
            #expect(beats.contains(clip.span.end.ticks) && clip.transitionIn == nil && clip.duration <= s(2.5))
        }
        // Si tiene la parte centrale, e l'audio separato resta in sincrono.
        let v = p.clip(id[1])!, a = p.clip(audio)!, t = v.start + s(0.5)
        #expect(v.media!.sourceRange.start > s(5))
        #expect(abs((v.sourceTime(atLocal: t - v.start)! - a.sourceTime(atLocal: t - a.start)!).seconds) < 1e-6)
    }

    @Test func shortClipsSurvive() throws {
        var (p, id, music) = sample([0.15, 0.8, 3])
        try p.cutToBeats(of: music, every: 8)
        #expect(p.clip(id[0])!.duration == s(0.15))
        #expect(p.beats(of: music).contains(p.clip(id[1])!.span.end))
    }

    @Test func tracks() throws {
        var (p, _, _) = sample()
        p.place(Clip(content: .text(.init(string: "t")), duration: s(1)), onKind: .text)
        p.place(Clip(content: .sticker(name: "x"), duration: s(1)), onKind: .sticker)
        #expect(p.tracks.map(\.kind) == [.main, .sticker, .text, .audio])
        try p.moveTrack(p.tracks[1].id, up: true)
        #expect(p.tracks.map(\.kind) == [.main, .text, .sticker, .audio])
        let ids = p.tracks.map(\.id)
        #expect(throws: EditError.incompatibleTrack) { try p.moveTrack(ids[2], up: true) }
        #expect(throws: EditError.incompatibleTrack) { try p.moveTrack(ids[1], up: false) }
        try p.updateTrack(ids[0]) { $0.isLocked = true }
        try p.updateTrack(ids[0]) { $0.isLocked = false }
        #expect(!p.tracks[0].isLocked)
    }

    @Test func processedAudioAndBack() throws {
        var (p, id, _) = sample()
        let original = p.clip(id[0])!.media!.assetID
        let clean = MediaAsset(kind: .audio, name: "Pulita", relativePath: "c", duration: s(20), hasAudio: true)
        var tagged = clean
        tagged.originalID = original
        let audio = try p.useProcessedAudio(tagged, for: id[0])
        #expect(p.clip(id[0])!.media!.audioDetached && p.clip(audio)!.media!.assetID == clean.id)
        #expect(p.clip(audio)!.span == p.clip(id[0])!.span)
        try p.restoreOriginalAudio(audio)
        #expect(p.clip(audio)!.media!.assetID == original)
    }

    /// Video orizzontale in un canvas verticale, con il soggetto che attraversa la scena.
    @Test func reframeKeepsSubjectAndEdges() {
        var c = Clip(content: .adjustment, duration: s(10))
        let source = 16.0 / 9, canvas = Vec2(1080, 1920)
        let samples = (0...100).map { i -> SubjectSample in
            let t = Double(i) / 10
            let jitter = i % 2 == 0 ? 0.004 : -0.004
            return .init(time: s(t), center: Vec2(min(max(0.1 + 0.08 * t, 0.2), 0.8) + jitter, 0.5))
        }
        c.reframe(samples, sourceAspect: source, canvasAspect: canvas.x / canvas.y)
        #expect(c.transform.position.keyframes.count < 14)
        for i in stride(from: 10, through: 90, by: 5) {
            let t = s(Double(i) / 10)
            let subject = c.canvasPoint(ofImage: samples[i].center, at: t, sourceAspect: source, canvasSize: canvas)!
            #expect(abs(subject.x - 0.5) < 0.12)
            // I quattro angoli del canvas cadono sempre dentro l'immagine.
            for corner in [Vec2(0, 0), Vec2(1, 0), Vec2(0, 1), Vec2(1, 1)] {
                let p = c.imagePoint(underCanvas: corner, at: t, sourceAspect: source, canvasSize: canvas)!
                #expect(p.x > -1e-6 && p.x < 1 + 1e-6 && p.y > -1e-6 && p.y < 1 + 1e-6)
            }
        }
        var still = Clip(content: .adjustment, duration: s(2))
        still.reframe([.init(time: s(0), center: Vec2(0.9, 0.5)), .init(time: s(1), center: Vec2(0.9, 0.5))],
                      sourceAspect: source, canvasAspect: canvas.x / canvas.y)
        #expect(!still.transform.position.isAnimated && still.transform.position.base.x < -0.5)
    }

    @Test func followKeepsOffset() {
        var t = Clip(content: .text(.init(string: "x")), start: s(2), duration: s(4))
        t.transform.position = .init(Vec2(0.1, -0.2))
        t.follow((0...40).map { (s(2 + Double($0) / 10), Vec2(0.3 + Double($0) * 0.01, 0.5)) })
        let p = t.transform.position.value(at: s(3))
        #expect(abs(p.x - 0.4) < 0.01 && abs(p.y + 0.2) < 0.01)
        t.resetTransform()
        #expect(!t.transform.position.isAnimated)
    }
}
