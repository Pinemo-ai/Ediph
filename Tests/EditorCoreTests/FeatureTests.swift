#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct ColorTests {
    @Test func curveIsMonotoneAndExact() {
        let c = ToneCurve([Vec2(0, 0), Vec2(0.25, 0.1), Vec2(0.3, 0.6), Vec2(1, 1)])
        #expect(abs(c.value(0.25) - 0.1) < 1e-9 && abs(c.value(0.3) - 0.6) < 1e-9)
        var last = -1.0
        for i in 0...500 { let v = c.value(Double(i) / 500); #expect(v >= last - 1e-9); last = v }
        #expect(abs(ToneCurve(ToneCurve.identity).value(0.37) - 0.37) < 1e-9)
    }
    @Test func hslRoundTripAndBands() {
        for c in [[0.2, 0.5, 0.9], [0.9, 0.1, 0.1], [0.4, 0.4, 0.4], [1, 1, 0]] {
            let (h, sat, l) = ColorCube.toHSL(c), back = ColorCube.toRGB(h, sat, l)
            for k in 0..<3 { #expect(abs(back[k] - c[k]) < 1e-9) }
        }
        var r = ColorCube.Recipe()
        r.saturation[4] = -1                                   // solo i blu
        let blue = ColorCube.adjustBands([0.1, 0.1, 0.9], r), red = ColorCube.adjustBands([0.9, 0.1, 0.1], r)
        #expect(abs(blue[0] - blue[2]) < 1e-9 && red == [0.9, 0.1, 0.1])
    }
    @Test func cubeFile() throws {
        let identity = ColorCube.bake(.init(), lut: nil)
        let lut = CubeLUT(title: "Prova", size: ColorCube.size, values: identity)
        let again = try CubeLUT(text: "# commento\n" + lut.text())
        #expect(again.title == "Prova" && again.size == 33)
        let v = again.apply([0.21, 0.64, 0.83])
        #expect(abs(v[0] - 0.21) < 1e-4 && abs(v[1] - 0.64) < 1e-4 && abs(v[2] - 0.83) < 1e-4)
        #expect(throws: CubeLUT.ParseError.unsupported1D) { try CubeLUT(text: "LUT_1D_SIZE 4") }
        #expect(throws: CubeLUT.ParseError.self) { try CubeLUT(text: "LUT_3D_SIZE 2\n0 0 0") }
        // Inversione al 50%: tutto diventa grigio medio.
        var r = ColorCube.Recipe(); r.lutPath = "x"; r.lutIntensity = 0.5
        let inverted = CubeLUT(title: "", size: 2, values: (0..<8).flatMap { i in [i & 1, i >> 1 & 1, i >> 2].map { Float(1 - $0) } })
        #expect(ColorCube.bake(r, lut: inverted).allSatisfy { abs($0 - 0.5) < 1e-5 })
    }
    @Test func wheel() {
        let p = Vec2(0.3, -0.5), rgb = ColorWheel.offset(p), q = ColorWheel.position(rgb)
        #expect(abs(rgb.reduce(0, +)) < 1e-9 && abs(p.x - q.x) < 1e-9 && abs(p.y - q.y) < 1e-9)
    }
}

@Suite struct AudioTests {
    /// Colpi di cassa a 125 bpm con rumore di fondo.
    @Test func beats() {
        let rate = 11_025.0, period = 60 / 125.0
        var seed: UInt64 = 3
        let samples = (0..<Int(rate * 20)).map { i -> Float in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = Float(seed >> 40) / Float(1 << 24) - 0.5
            let t = Double(i) / rate, phase = (t - 0.15).truncatingRemainder(dividingBy: period)
            let kick = t < 0.15 ? 0 : sin(2 * .pi * 60 * phase) * exp(-phase * 18)
            return Float(kick) * 0.8 + noise * 0.05
        }
        let beats = BeatDetector.beats(samples: samples, rate: rate)
        #expect((38...43).contains(beats.count))
        for b in beats.dropFirst(2).dropLast() {
            let e = (b.seconds - 0.15) / period
            #expect(abs(e - e.rounded()) * period < 0.04)
        }
        #expect(BeatDetector.beats(samples: [Float](repeating: 0, count: 60_000), rate: rate).isEmpty)
    }
    @Test func voiceAndDucking() throws {
        let rate = 8000.0
        let samples = (0..<Int(rate * 10)).map { i -> Float in
            let t = Double(i) / rate
            return (t > 2 && t < 4) || (t > 7 && t < 8) ? Float(sin(t * 900)) * 0.5 : Float(sin(t * 700)) * 0.004
        }
        let spans = VoiceActivity.spans(AudioLevels(samples: samples, rate: rate))
        #expect(spans.count == 2 && abs(spans[0].start.seconds - 2) < 0.05 && abs(spans[1].end.seconds - 8) < 0.05)

        var p = Project(name: "x")
        let asset = MediaAsset(kind: .audio, name: "m", relativePath: "m", duration: s(20), hasAudio: true)
        p.media[asset.id] = asset
        let music = Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: s(10)))), duration: s(10))
        p.place(music, onKind: .audio)
        try p.duck(music.id, under: spans)
        let v = p.clip(music.id)!.volume
        #expect(v.value(at: s(1)) == 1 && abs(v.value(at: s(3)) - 0.25) < 1e-6 && v.value(at: s(5.5)) == 1)
        try p.duck(music.id, under: spans)                     // rifarlo non abbassa due volte
        #expect(abs(p.clip(music.id)!.volume.value(at: s(3)) - 0.25) < 1e-6)
    }
    @Test func sourceSpansReachTheTimeline() {
        var c = Clip(content: .media(.init(assetID: UUID(), sourceRange: .init(start: s(10), duration: s(8)))), start: s(3), duration: s(4), speed: .constant(2))
        #expect(c.timelineSpan(ofSource: .init(from: s(12), to: s(14))) == .init(from: s(4), to: s(5)))
        #expect(c.timelineSpan(ofSource: .init(from: s(0), to: s(9))) == nil)
        c.speed = SpeedCurve(points: [.init(0, 1), .init(1, 3)])
        let back = c.timelineSpan(ofSource: .init(from: s(12), to: s(18)))!
        #expect(abs((c.sourceTime(atLocal: back.start - c.start)! - s(12)).seconds) < 1e-5 && back.end == s(7))
    }
    @Test func manualFades() {
        var c = Clip(content: .adjustment, start: s(1), duration: s(4))
        c.fadeIn = s(1); c.fadeOut = s(2)
        let r = c.volumeRamps()
        #expect(r.first!.from == 0 && r.last!.to == 0)
        #expect(abs(r.first { $0.span.contains(s(2.5)) }!.from - 1) < 0.01)
    }
}

@Suite struct TextTests {
    private func words(_ list: [(String, Double, Double)]) -> [TextContent.Word] {
        list.map { .init(text: $0.0, span: .init(from: s($0.1), to: s($0.2))) }
    }
    @Test func subtitles() {
        let w = words([("Ciao", 0, 0.3), ("a", 0.3, 0.4), ("tutti.", 0.4, 0.8), ("Oggi", 0.9, 1.2),
                       ("montiamo", 1.2, 1.7), ("un", 1.7, 1.8), ("video", 1.8, 2.2), ("bellissimo", 4, 4.6)])
        let clips = SubtitleBuilder.clips(from: w, style: TextStyle())
        #expect(clips.map { if case .text(let t) = $0.content { return t.string } else { return "" } }
            == ["Ciao a tutti.", "Oggi montiamo un video", "bellissimo"])
        for (a, b) in zip(clips, clips.dropFirst()) { #expect(a.span.end <= b.start) }

        var p = Project(name: "x")
        p.place(Clip(content: .text(.init(string: "A mano")), start: s(0), duration: s(5)), onKind: .text)
        p.replaceSubtitles(with: clips)
        p.replaceSubtitles(with: clips)
        #expect(p.tracks.flatMap(\.clips).count == 4)
    }
    @Test func animationAndHighlight() {
        var style = TextStyle(); style.animation = .typewriter; style.highlight = .white
        let t = Clip(content: .text(.init(string: "Uno due", words: words([("Uno", 0, 1), ("due", 1, 2)]), style: style)),
                     start: s(10), duration: s(3))
        #expect(t.textState(at: s(10.01))!.frame.visibleCharacters == 1)
        #expect(t.textState(at: s(12))!.frame.visibleCharacters == 7)
        #expect(t.textState(at: s(10.5))!.frame.highlightedWord == 0 && t.textState(at: s(11.5))!.frame.highlightedWord == 1)
        style.animation = .pop
        let u = Clip(content: .text(.init(string: "x", style: style)), duration: s(2))
        #expect(abs(u.textState(at: s(1))!.motion.scale - 1) < 1e-9 && u.textState(at: .zero)!.motion.opacity == 0)
    }
}

@Suite struct ProjectFeatureTests {
    private func sample() -> (Project, [Clip.ID]) {
        var p = Project(name: "Test")
        let a = MediaAsset(kind: .video, name: "a", relativePath: "a", duration: s(20), hasAudio: true)
        p.media[a.id] = a
        let c = (0..<3).map { _ in Clip(content: .media(.init(assetID: a.id, sourceRange: .init(start: s(8), duration: s(4)))), duration: s(4)) }
        c.forEach { p.appendToMain($0) }
        return (p, c.map(\.id))
    }
    @Test func overlayRoundTripAndOrder() throws {
        var (p, id) = sample()
        p.place(Clip(content: .text(.init(string: "t")), duration: s(2)), onKind: .text)
        try p.toggleOverlay(id[1])
        #expect(p.tracks.map(\.kind) == [.main, .overlay, .text])          // il testo resta sopra
        #expect(p.duration == s(8) && p.clip(id[1])!.transform.scale.base == 0.4)
        try p.toggleOverlay(id[1])
        #expect(p.tracks[0].clips.count == 3 && p.duration == s(12))
        var q = p
        let extra = Clip(content: .adjustment, duration: s(1))
        q.insertIntoMain(extra, at: s(5))
        #expect(q.tracks[0].clips[2].id == extra.id)
        let copy = try p.duplicate(id[0])
        #expect(p.tracks[0].clips[1].id == copy)
    }
    @Test func typingDoesNotRebuildTheComposition() throws {
        var (p, id) = sample()
        let t = Clip(content: .text(.init(string: "a")), start: s(1), duration: s(2))
        p.place(t, onKind: .text)
        let key = p.structureKey
        try p.update(t.id) { $0.content = .text(.init(string: "abc")) }
        #expect(p.structureKey == key)
        try p.trimEnd(id[2], by: s(-1))
        #expect(p.structureKey != key)
    }
    @Test func junctionsMeetInTheMiddle() throws {
        var (p, id) = sample()
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        let l = TimelineLayout(pointsPerSecond: 100)
        let a = l.frame(of: p.clip(id[0])!, trackIndex: 0, in: p), b = l.frame(of: p.clip(id[1])!, trackIndex: 0, in: p)
        #expect(a.maxX == 350 && b.minX == 350)
        #expect(l.hitTest(CGPoint(x: 352, y: 32), in: p, selection: nil) == .junction(id[1]))
        #expect(l.hitTest(CGPoint(x: 352, y: 4), in: p, selection: nil) == .clip(id[1]))
    }
    @Test func keyframeButton() throws {
        var (p, id) = sample()
        try p.update(id[0]) { $0.toggleTransformKeyframe(at: s(1), tolerance: s(0.02)) }
        try p.update(id[0]) { $0.transform.scale.set(2, at: s(3)) }
        #expect(p.clip(id[0])!.keyframeTimes == [s(1), s(3)])
        try p.update(id[0]) { $0.toggleTransformKeyframe(at: s(1.01), tolerance: s(0.02)) }
        #expect(p.clip(id[0])!.keyframeTimes == [s(3)])
    }
    /// Un progetto salvato dalla prima versione, senza i campi nuovi, si apre ancora.
    @Test func oldProjectsStillOpen() throws {
        let (p, _) = sample()
        let text = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
        for key in ["fadeIn", "beats", "resource", "isSubtitle"] { #expect(!text.contains(key)) }
        #expect(try ProjectStore.decode(Data(text.utf8)) == p)
    }
    @Test func library() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let (p, _) = sample()
        try await store.save(p)
        let copy = try await store.duplicate(p.id)
        try await store.rename(p.id, to: "Vacanze")
        #expect(Set(await store.list().map(\.name)) == ["Vacanze", "Test (copia)"])
        try await store.delete(copy)
        #expect(await store.list().count == 1)
    }
}
