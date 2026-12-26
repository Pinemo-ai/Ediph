import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }
private func near(_ a: MediaTime, _ b: Double) -> Bool { abs(a.seconds - b) < 1e-5 }

@Suite struct TalkTests {
    private func talk() -> (Project, Clip.ID) {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "v", duration: s(60), hasAudio: true)
        let m = MediaAsset(kind: .audio, name: "m", relativePath: "m", duration: s(60), hasAudio: true)
        p.media[v.id] = v; p.media[m.id] = m
        let clip = Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: .zero, duration: s(20)))), duration: s(20))
        p.appendToMain(clip)
        p.place(Clip(content: .media(.init(assetID: m.id, sourceRange: .init(start: .zero, duration: s(18)))), duration: s(18)), onKind: .audio)
        return (p, clip.id)
    }

    @Test func gapsLeaveBreathingRoom() {
        let voice = [TimeSpan(from: s(1), to: s(4)), .init(from: s(4.3), to: s(6)), .init(from: s(9), to: s(12))]
        let gaps = Silence.gaps(in: .init(start: .zero, duration: s(15)), voice: voice, minimum: 0.5, padding: 0.1)
        #expect(gaps.count == 3 && near(gaps[0].start, 0) && near(gaps[0].end, 0.9) && near(gaps[1].start, 6.1) && near(gaps[1].end, 8.9) && near(gaps[2].start, 12.1))
    }

    @Test func removingSilencesKeepsLayersInPlace() throws {
        var (p, id) = talk()
        let audio = try p.detachAudio(id)
        func text(_ a: Double, _ b: Double) -> Clip { Clip(content: .text(.init(string: "x", style: TextStyle())), start: s(a), duration: s(b - a)) }
        let before = text(1, 2), across = text(4, 9), inside = text(5.2, 5.8), after = text(12, 14)
        for t in [before, across, inside, after] { p.place(t, onKind: .text) }
        let saved = try p.removeSilences([.init(from: s(5), to: s(8)), .init(from: s(10), to: s(11))])
        #expect(near(saved, 4) || near(p.tracks[0].clips.last!.span.end, 16))
        #expect(near(p.clip(before.id)!.start, 1) && p.clip(inside.id) == nil)
        #expect(near(p.clip(across.id)!.duration, 2) && near(p.clip(after.id)!.start, 8))
        // Il suono separato resta in sincrono con ogni pezzo di video.
        let main = p.tracks[0].clips
        #expect(main.count == 3 && p.clip(audio) != nil)
        for clip in main {
            let sound = p.tracks.filter { $0.kind == .audio }.flatMap(\.clips).first { $0.linkID == clip.linkID && clip.linkID != nil }
            #expect(sound?.start == clip.start && sound?.media?.sourceRange == clip.media?.sourceRange)
        }
        // La musica non si tocca.
        #expect(p.tracks.filter { $0.kind == .audio }.flatMap(\.clips).contains { $0.linkID == nil && near($0.duration, 18) })
    }

    @Test func freezeHoldsTheFrame() throws {
        var (p, id) = talk()
        try p.update(id) { $0.transform.scale = Animatable(1, keyframes: [.init(time: .zero, value: 1, easing: .linear), .init(time: s(10), value: 2, easing: .linear)]) }
        let title = Clip(content: .text(.init(string: "x", style: TextStyle())), start: s(12), duration: s(2))
        p.place(title, onKind: .text)
        let image = MediaAsset(kind: .image, name: "i", relativePath: "i", duration: .zero, hasAudio: false)
        let still = try p.freeze(id, at: s(5), image: image, duration: s(2))
        let c = p.clip(still)!
        #expect(near(c.start, 5) && near(p.tracks[0].clips.last!.span.end, 22) && abs(c.transform.scale.value(at: s(1)) - 1.5) < 1e-6)
        #expect(near(p.clip(title.id)!.start, 14) && p.tracks[0].clips.count == 3)
        #expect(p.tracks[0].clips[2].media?.sourceRange.start == s(5))
        let first = try p.freeze(p.tracks[0].clips[0].id, at: .zero, image: image, duration: s(1))
        #expect(p.tracks[0].clips[0].id == first)
    }

    @Test func personStandsInFrontOfText() throws {
        var (p, id) = talk()
        _ = try p.split(id, at: s(6))
        let title = Clip(content: .text(.init(string: "x", style: TextStyle())), start: s(4), duration: s(4))
        p.place(title, onKind: .text)
        try p.placeBehindPerson(title.id)
        let t = p.path(of: title.id)!.track
        #expect(p.tracks[t + 1].kind == .overlay && p.tracks[t + 1].clips.count == 2)
        let copies = p.tracks[t + 1].clips
        #expect(near(copies[0].start, 4) && near(copies[1].span.end, 8) && copies.allSatisfy { $0.effect(.removeBackground) != nil && $0.media!.audioDetached })
        #expect(near(copies[0].media!.sourceRange.start, 4) && near(copies[1].media!.sourceRange.start, 6))
    }

    @Test func correctionsReachEveryLine() {
        var p = Project(name: "Test")
        let words = ["Uso", "edif,", "ogni", "giorno.", "Edif", "è", "comodo."].enumerated().map {
            TextContent.Word(text: $1, span: .init(start: s(Double($0) * 0.4), duration: s(0.3)))
        }
        p.replaceSubtitles(with: SubtitleBuilder.clips(from: words, style: TextStyle()))
        #expect(p.correctSubtitles("EDIF", to: "Ediph") == 2)
        let texts = p.tracks.flatMap(\.clips).compactMap { c -> TextContent? in if case .text(let t) = c.content { t } else { nil } }
        #expect(texts.map(\.string) == ["Uso Ediph, ogni giorno.", "Ediph è comodo."] && texts[0].words[1].text == "Ediph,")
        #expect(p.correctSubtitles("manca", to: "x") == 0)
    }

    @Test func highlightsAreWholeSentences() throws {
        var words: [TextContent.Word] = [], t = 0.0
        func say(_ text: String, pace: Double = 0.35) {
            for w in text.split(separator: " ") { words.append(.init(text: String(w), span: .init(start: s(t), duration: s(pace * 0.8)))); t += pace }
            t += 0.5
        }
        for _ in 0..<12 { say("E allora poi siamo andati avanti piano piano.", pace: 0.7) }
        let mark = t
        say("Perché il 90% delle persone sbaglia questo passaggio?")
        for _ in 0..<8 { say("La risposta è semplice e la vediamo subito insieme con un esempio.") }
        for _ in 0..<12 { say("E allora poi siamo andati avanti piano piano.", pace: 0.7) }
        let found = HighlightFinder.find(in: words, count: 3)
        #expect(abs(found[0].span.start.seconds - (mark - 0.15)) < 0.01 && (15...61).contains(found[0].span.duration.seconds))
        #expect(found[0].title.hasPrefix("Perché il 90%") && found[0].reasons.contains("si apre con una domanda"))
        #expect(!found[0].span.overlaps(found[1].span))

        let (p, _) = talk()
        let part = try p.excerpt(.init(from: s(5), to: s(12)), name: "Breve")
        #expect(part.id != p.id && near(part.duration, 7) && near(part.tracks[0].clips[0].media!.sourceRange.start, 5))
        #expect(near(part.tracks.first { $0.kind == .audio }!.clips[0].start, 0))
    }
}

@Suite struct StabilizationTests {
    @Test func removesShakeKeepsPan() {
        // Panoramica lenta con mano che trema.
        let path = (0..<300).map { i in Vec2(Double(i) * 0.0008 + 0.006 * sin(Double(i) * 1.9), 0.005 * cos(Double(i) * 2.3)) }
        let motion = zip(path, path.dropFirst()).map { Vec2($1.x - $0.x, $1.y - $0.y) }
        var steady = Stabilization(start: 2, step: 1.0 / 30, motion: motion)
        #expect(steady.gain > 0.9 && steady.zoom > 1 && steady.zoom < 1.2)
        for strength in Stabilization.Strength.allCases {
            steady.apply(strength)
            // L'ingrandimento copre sempre lo spostamento: mai un bordo nero.
            let margin = (steady.zoom - 1) / 2 / steady.zoom
            #expect(steady.offsets.allSatisfy { abs($0.x) <= margin + 1e-9 && abs($0.y) <= margin + 1e-9 })
        }
    }

    @Test func followsTheFileNotTheTimeline() {
        let steady = Stabilization(start: 0, step: 0.1, motion: (0..<100).map { Vec2($0 % 2 == 0 ? 0.02 : -0.02, 0) })
        var reference = MediaReference(assetID: UUID(), sourceRange: .init(start: s(4), duration: s(2)))
        reference.steady = steady
        var clip = Clip(content: .media(reference), start: s(7), duration: s(4))
        clip.speed = .constant(0.5)
        let size = Vec2(1080, 1920)
        // Un'immagine grande quanto il canvas, a metà velocità: 1 s di clip sono 0,5 s di file.
        let m = clip.canvasToSourceUV(at: s(8), sourceSize: size, preferred: .identity, canvasSize: size)!
        let center = m.apply(Vec2(0.5, 0.5))
        #expect(abs(center.x - (0.5 - steady.offset(at: s(4.5)).x)) < 1e-9)
        for corner in [Vec2(0, 0), Vec2(1, 1), Vec2(0, 1), Vec2(1, 0)] {
            let uv = m.apply(corner)
            #expect((-1e-9...1 + 1e-9).contains(uv.x) && (-1e-9...1 + 1e-9).contains(uv.y))
        }
    }
}
