import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }
private func near(_ a: MediaTime, _ b: Double, _ e: Double = 1e-6) -> Bool { abs(a.seconds - b) < e }

@Suite struct AudioSyncTests {
    private func project(source: (Double, Double) = (10, 20), start: Double = 3) -> (Project, Clip.ID, Clip.ID) {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "v", duration: s(40), hasAudio: true)
        let m = MediaAsset(kind: .audio, name: "m", relativePath: "m", duration: s(60), hasAudio: true)
        p.media[v.id] = v; p.media[m.id] = m
        let video = Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: s(2), duration: s(30)))), duration: s(30))
        p.appendToMain(video)
        let music = Clip(content: .media(.init(assetID: m.id, sourceRange: .init(start: s(source.0), duration: s(source.1)))),
                         start: s(start), duration: s(source.1))
        p.place(music, onKind: .audio)
        return (p, video.id, music.id)
    }

    @Test func nudgeMovesTheSoundNotTheClip() throws {
        var (p, _, id) = project()
        try p.nudgeAudio(id, by: s(0.001))
        var c = p.clip(id)!
        #expect(near(c.start, 3) && near(c.duration, 20) && near(c.media!.sourceRange.start, 9.999))
        try p.nudgeAudio(id, by: s(-0.001))
        #expect(p.clip(id)!.media!.sourceRange.start == s(10))          // andata e ritorno esatti
        // Più ritardo del materiale disponibile: la clip comincia dopo, il suono resta giusto.
        try p.nudgeAudio(id, by: s(12))
        c = p.clip(id)!
        #expect(near(c.start, 5) && near(c.media!.sourceRange.start, 0) && near(c.span.end, 23))
        // Fine del file: si accorcia la coda.
        var (q, _, last) = project(source: (40, 20))
        try q.nudgeAudio(last, by: s(-5))
        #expect(near(q.clip(last)!.media!.sourceRange.end, 60) && near(q.clip(last)!.duration, 15))
        #expect(throws: EditError.self) { try q.nudgeAudio(last, by: s(-30)) }
    }

    /// Un brano sintetico registrato con ritardo, eco e rumore.
    @Test(arguments: [0.0, 1.2345, 17.003]) func alignmentIsAccurate(delay: Double) throws {
        let rate = 11_025.0
        var seed: UInt64 = 7
        func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 2 - 1 }
        var song = [Float](repeating: 0, count: Int(rate * 40))
        var t = 0.0
        while t < 39 {
            let i0 = Int(t * rate), f = 150 + 900 * Double(abs(random()))
            for i in 0..<Int(rate * 0.15) where i0 + i < song.count {
                song[i0 + i] += Float(sin(2 * .pi * f * Double(i) / rate) * exp(-Double(i) / rate * 25)) * 0.6
            }
            t += 0.12 + 0.35 * Double(abs(random()))
        }
        let from = Int((delay * rate).rounded())
        var recorded = [Float](repeating: 0, count: Int(rate * 15))
        for i in recorded.indices {
            recorded[i] = song[from + i] * 0.3 + (from + i > 900 ? song[from + i - 900] * 0.1 : 0) + random() * 0.02
        }
        let match = try #require(AudioAligner.match(reference: recorded, target: song, rate: rate))
        #expect(abs(match.offset - Double(from) / rate) < 0.0005)
        #expect(match.isReliable)

        // E il montaggio finisce in sincrono: allo stesso istante suonano gli stessi campioni.
        var (p, video, music) = project()
        let delta = try #require(p.nudge(aligning: music, to: video, offset: match.offset))
        try p.nudgeAudio(music, by: delta)
        let m = p.clip(music)!, v = p.clip(video)!, now = m.start + s(1)
        #expect(abs((m.sourceTime(atLocal: now - m.start)! - v.sourceTime(atLocal: now - v.start)!).seconds - match.offset) < 1e-6)
    }

    @Test func unrelatedSoundIsNotTrusted() {
        var seed: UInt64 = 3
        func noise(_ n: Int) -> [Float] { (0..<n).map { _ in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) - 0.5 } }
        let match = AudioAligner.match(reference: noise(110_250), target: noise(330_750), rate: 11_025)
        #expect(match?.isReliable != true)
    }

    @Test func shortPartChangesSpeed() throws {
        var (p, video, music) = project()
        let part = try p.changeSpeed(of: music, from: s(8), length: s(0.2), to: 0.5)
        let clips = p.tracks.first { $0.kind == .audio }!.clips
        #expect(clips.count == 3 && near(p.clip(part)!.start, 8) && near(p.clip(part)!.duration, 0.4))
        #expect(zip(clips, clips.dropFirst()).allSatisfy { $0.span.end == $1.start })          // nessun buco
        #expect(near(clips[2].span.end, 23.2))
        let fast = try p.changeSpeed(of: video, from: .zero, length: s(1), to: 2)
        #expect(fast == video && near(p.duration, 29.5))
        #expect(throws: EditError.self) { try p.changeSpeed(of: music, from: s(28), length: s(1), to: 2) }
    }

    @Test func musicFitsTheVideo() throws {
        var (p, _, music) = project()
        try p.fit(music, to: s(16))
        #expect(near(p.clip(music)!.duration, 16, 1e-5) && abs(p.clip(music)!.speed.average - 1.25) < 1e-9)
        #expect(throws: EditError.self) { try p.fit(music, to: s(0.5)) }
    }

    @Test func pulseFollowsBeats() throws {
        var (p, video, _) = project()
        try p.pulse(.zoom, on: video, beats: (0..<20).map { s(1 + Double($0) * 0.5) }, every: 2, amount: 0.6)
        let e = p.clip(video)!.effect(.zoom)!.parameters["amount"]!
        #expect(abs(e.value(at: s(1)) - 0.6) < 1e-9 && e.value(at: s(1.5)) < 1e-9 && abs(e.value(at: s(2)) - 0.6) < 1e-9)
        #expect(e.value(at: s(1.96)) < 1e-9 && e.value(at: s(0.5)) < 1e-9)
    }

    @Test func catalogIsComplete() {
        let listed = Transition.Kind.groups.flatMap(\.items).map(\.kind)
        #expect(Set(listed) == Set(Transition.Kind.allCases) && listed.count == Transition.Kind.allCases.count)
        #expect(Transition.Kind.allCases.firstIndex(of: .slide) == 3 && Transition.Kind.allCases.firstIndex(of: .colorSwap) == 35)
        #expect(Set(EffectInfo.all.map(\.kind)).count == EffectInfo.all.count)
    }
}

@Suite struct KaraokeTests {
    private let music = Clip(content: .media(.init(assetID: UUID(), sourceRange: .init(start: s(10), duration: s(40)))), start: s(2), duration: s(40))

    @Test func readsTimedLyrics() {
        let lines = Karaoke.parse(lrc: """
        [ar: Prova]
        [offset:+500]
        [00:12.50]Prima riga
        [00:30.00][00:20.00]Ritornello
        [00:15.00] <00:15.00> Uno <00:15.40> due <00:16.00>
        [01:02,25]Virgola
        """)
        #expect(lines.map(\.text) == ["Prima riga", "Uno due", "Ritornello", "Ritornello", "Virgola"])
        #expect(lines.map(\.start) == [12, 14.5, 19.5, 29.5, 61.75])
        #expect(lines[1].wordStarts == [14.5, 14.9] && lines[1].end == 15.5)
        #expect(Karaoke.lines(of: "  Ciao   mondo \n\n[Strofa 1]\r\nAncora") == ["Ciao mondo", "Ancora"])
    }

    @Test func linesFollowTheMusic() {
        let lines = [LyricLine(text: "Prima riga qui", start: 12), LyricLine(text: "Seconda", start: 14, end: 15),
                     LyricLine(text: "Fuori", start: 70)]
        let clips = Karaoke.clips(for: lines, music: music, style: Karaoke.style)
        #expect(clips.count == 2)
        guard case .text(let first) = clips[0].content, case .text(let second) = clips[1].content else { return #expect(Bool(false)) }
        #expect(first.string == "Prima riga qui\nSeconda" && second.string == "Seconda")
        // Il file al secondo 12 suona al secondo 4 del montaggio; la riga compare in anticipo.
        #expect(near(clips[0].start, 2.8) && near(first.words[0].span.start, 1.2))
        #expect(first.words.count == 3 && zip(first.words, first.words.dropFirst()).allSatisfy { $0.span.start < $1.span.start })
        #expect(clips[0].span.end <= clips[1].start)
        // Musica al doppio della velocità: il testo la segue.
        var fast = music; fast.speed = .constant(2); fast.duration = s(20)
        #expect(near(Karaoke.clips(for: [lines[1]], music: fast, style: Karaoke.style)[0].span.end, 4.5, 1e-5))
    }
}
