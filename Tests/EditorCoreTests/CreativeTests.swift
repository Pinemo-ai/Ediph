import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }
private func near(_ a: MediaTime, _ b: Double, _ e: Double = 1e-5) -> Bool { abs(a.seconds - b) < e }

@Suite struct LookTests {
    @Test func looksAreSmoothAndSafe() {
        #expect(Set(Look.all.map(\.name)).count == Look.all.count && Set(Look.all.map(\.group)).count == Look.Group.allCases.count)
        for look in Look.all {
            var last = -1.0
            for i in 0...32 {
                let v = look.apply([Double(i) / 32, Double(i) / 32, Double(i) / 32])
                let y = 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
                #expect(v.allSatisfy { (0...1).contains($0) } && y >= last - 1e-6, "\(look.name)")        // nessuna inversione di tono
                last = y
            }
            #expect(look.apply([0, 0, 0]).max()! < 0.2 && look.apply([1, 1, 1]).min()! > 0.75, "\(look.name)")
        }
        var recipe = ColorCube.Recipe()
        recipe.look = "Pop"
        #expect(!recipe.isIdentity && ColorCube.bake(recipe, lut: nil) != ColorCube.bake(.init(), lut: nil))
    }

    private func image(_ tint: [Double], _ level: Double, _ spread: Double) -> [[Double]] {
        (0..<900).map { i in
            let v = level + spread * (Double(i % 30) / 29 - 0.5), w = Double(i / 30) / 29 - 0.5
            return [v + tint[0] + w * 0.1, v + tint[1], v + tint[2] - w * 0.1].map { min(max($0, 0), 1) }
        }
    }

    @Test func matchBringsClipsTogether() throws {
        let a = image([0, 0, 0.05], 0.4, 0.5), b = image([0.07, 0.01, -0.05], 0.52, 0.65)
        let from = ColorStatistics(rgb: a)!, to = ColorStatistics(rgb: b)!
        let lut = ColorMatch.lut(from: from, to: to, title: "x")
        let after = ColorStatistics(rgb: a.map { lut.apply($0) })!
        for k in 0..<3 { #expect(abs(after.mean[k] - to.mean[k]) < abs(from.mean[k] - to.mean[k]) * 0.4 + 0.005) }
        #expect(try CubeLUT(text: lut.text()).size == 25)
        #expect(lut.apply([0, 0, 0]).max()! < 0.03 && lut.apply([1, 1, 1]).min()! > 0.97)
    }

    @Test func automaticFixesDarkAndWarm() {
        let dark = ColorMatch.automatic(ColorStatistics(rgb: image([0.05, 0, -0.05], 0.2, 0.3))!)
        #expect(dark["exposure"]! > 0.4 && dark["contrast"]! > 1.1 && dark["temperature"]! < -0.2)
        let fine = ColorMatch.automatic(ColorStatistics(rgb: image([0, 0, 0], 0.46, 0.9))!)
        #expect(abs(fine["exposure"]!) < 0.1 && fine["contrast"]! < 1.1 && abs(fine["temperature"]!) < 0.05)
    }
}

@Suite struct ScriptTests {
    private func words(_ text: String, gap: Double = 0.05) -> [TextContent.Word] {
        var t = 0.5
        return text.split(separator: " ").map { w in
            if w.hasPrefix("_") { t += 0.4 }
            defer { t += 0.3 + gap }
            return .init(text: w.replacingOccurrences(of: "_", with: ""), span: .init(start: s(t), duration: s(0.3)))
        }
    }

    @Test func findsHesitationsOnly() {
        let w = words("Ehm, oggi vediamo il il video, cioè, _tipo di montaggio molto molto semplice. Tipo questo. No, no.")
        let found = Script.hesitations(in: w).sorted().map { w[$0].text }
        #expect(found == ["Ehm,", "il", "cioè,"])
    }

    @Test func deletingWordsCutsTheVideo() throws {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "v", duration: s(60), hasAudio: true)
        p.media[v.id] = v
        p.appendToMain(Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: .zero, duration: s(10)))), duration: s(10)))
        let w = words("uno due tre quattro cinque", gap: 0.2)
        let spans = Script.spans(removing: [1, 2, 4], from: w)
        #expect(spans.count == 2 && spans[0].start > w[0].span.end && spans[0].end < w[3].span.start)
        try p.removeSilences(spans)
        let rest = Script.words(w, after: [1, 2, 4], removing: spans)
        #expect(rest.map(\.text) == ["uno", "quattro"])
        // La parola rimasta cade ancora sullo stesso istante del file.
        let clip = p.tracks[0].clips.first { $0.span.contains(rest[1].span.start) }!
        #expect(near(clip.sourceTime(atLocal: rest[1].span.start - clip.start)!, w[3].span.start.seconds, 1e-4))
    }

    @Test func subtitlesRoundTrip() {
        let file = "1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Ciao</i> a tutti\r\n\r\n2\r\n01:02:03.250 --> 01:02:04.000\r\nDue\r\nrighe\r\n"
        var p = Project(name: "Test")
        p.replaceSubtitles(with: SubRip.clips(from: file, style: TextStyle()))
        #expect(SubRip.text(of: p) == "1\n00:00:01,500 --> 00:00:03,000\nCiao a tutti\n\n2\n01:02:03,250 --> 01:02:04,000\nDue\nrighe\n")
    }
}

@Suite struct TemplateTests {
    private func template() -> (Project, [Clip.ID]) {
        var p = Project(name: "Test")
        let v = MediaAsset(kind: .video, name: "v", relativePath: "v", duration: s(60), hasAudio: true)
        p.media[v.id] = v
        let clips = [2.0, 3, 4].map { Clip(content: .media(.init(assetID: v.id, sourceRange: .init(start: .zero, duration: s($0)))), duration: s($0)) }
        clips.forEach { p.appendToMain($0) }
        return (p, clips.map(\.id))
    }

    @Test func rhythmSurvivesNewMedia() throws {
        var (p, id) = template()
        try p.setTransition(.init(kind: .cube, duration: s(0.5)), into: id[1])
        try p.update(id[0]) { $0.editEffect(.neon) { $0.parameters["amount"] = .init(1) } }
        _ = try p.detachAudio(id[2])
        let before = p.tracks[0].clips.map(\.span)
        #expect(p.templateSlots == id)
        let long = MediaAsset(kind: .video, name: "l", relativePath: "l", duration: s(10), hasAudio: true)
        let short = MediaAsset(kind: .video, name: "s", relativePath: "s", duration: s(2), hasAudio: false)
        let photo = MediaAsset(kind: .image, name: "i", relativePath: "i", duration: .zero, hasAudio: false)
        try p.replaceMedia(of: id[0], with: long)
        try p.replaceMedia(of: id[1], with: short)
        try p.replaceMedia(of: id[2], with: photo)
        #expect(p.tracks[0].clips.map(\.span) == before && p.tracks.count == 1)
        let c = p.tracks[0].clips
        #expect(near(c[0].media!.sourceRange.start, 4) && c[0].effect(.neon) != nil && c[1].transitionIn?.kind == .cube)
        #expect(abs(c[1].speed.average - 2.0 / 3) < 1e-6 && near(c[1].media!.sourceRange.duration, 2))
        let tiny = MediaAsset(kind: .video, name: "t", relativePath: "t", duration: s(0.5), hasAudio: false)
        try p.replaceMedia(of: id[0], with: tiny)
        #expect(near(p.clip(id[0])!.duration, 1))
    }

    @Test func coverFollowsTheFace() throws {
        var (p, id) = template()
        let samples = (0..<30).map { SubjectSample(time: s(0.5 + Double($0) / 15), center: Vec2(0.3 + Double($0) * 0.01, 0.4)) }
        // Ripresa verticale registrata in orizzontale: x raddrizzata = 1 - y registrata.
        let turn = Affine(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1)
        let cover = try p.cover(id[2], following: samples, size: Vec2(0.1, 0.2), pixelated: true, turn: turn)
        let c = p.clip(cover)!, base = p.clip(id[2])!
        #expect(near(c.start, base.start.seconds + 0.5, 0.05) && c.effect(.pixelate) != nil && c.media!.audioDetached)
        let mask = c.effect(.mask)!.parameters
        #expect(mask["w"]!.base == 0.2 && mask["h"]!.base == 0.1)
        let middle = s(1) , upright = 0.3 + 15 * 0.01
        #expect(abs(mask["x"]!.value(at: middle) - 0.4) < 0.01 && abs(mask["y"]!.value(at: middle) - (1 - upright)) < 0.02)
        #expect(p.path(of: cover)!.track == 1)
    }
}
