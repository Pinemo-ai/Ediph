import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct PitchTests {
    private let rate = 11_025.0
    /// Voce sintetica: fondamentale debole, molte armoniche, vibrato.
    private func voice(_ frequency: Double, seconds: Double, vibrato: Double = 0) -> [Float] {
        var phase = 0.0
        return (0..<Int(seconds * rate)).map { i in
            let t = Double(i) / rate
            let bend: Double = pow(2, vibrato / 1200 * sin(34.5575 * t))
            phase += 2 * Double.pi * frequency * bend / rate
            var x: Double = 0.1 * sin(phase)
            x += 0.2 * sin(2 * phase + 1)
            x += 0.12 * sin(3 * phase + 2)
            x += 0.05 * sin(4 * phase)
            return Float(x)
        }
    }

    @Test(arguments: [82.4, 110, 196, 261.63, 440, 659.3, 987.8]) func findsTheNote(frequency: Double) {
        let track = PitchDetector(rate: rate).track(voice(frequency, seconds: 0.6))
        let middle = track[8..<22]
        #expect(middle.allSatisfy { abs(Double($0) - PitchDetector.midi(frequency)) < 0.08 })        // 8 centesimi
    }

    @Test func silenceNoiseAndMelody() {
        let detector = PitchDetector(rate: rate)
        var seed: UInt64 = 5
        let noise = (0..<11_025).map { _ -> Float in seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) - 0.5 }
        #expect(detector.track([Float](repeating: 0, count: 11_025)).allSatisfy { $0 == 0 })
        #expect(detector.track(noise).filter { $0 > 0 }.count < 5)
        let song = voice(261.63, seconds: 0.5) + [Float](repeating: 0, count: 4000) + voice(392, seconds: 0.5, vibrato: 40)
        let overlay = PitchOverlay(step: 0.02, midi: detector.track(song))
        #expect(overlay.pitch(at: 0.25).map { overlay.name(of: PitchOverlay.reading($0).note) } == "Do")
        #expect(overlay.pitch(at: 0.68) == nil)
        #expect(overlay.pitch(at: 1.1).map { overlay.name(of: PitchOverlay.reading($0).note) } == "Sol")
    }

    @Test func namesAndTuning() {
        typealias P = PitchOverlay
        #expect(P.name(of: 69, naming: .italian, showsOctave: true) == "La3" && P.name(of: 69, naming: .english, showsOctave: true) == "A4")
        #expect(P.name(of: 60, naming: .italian, showsOctave: true) == "Do3" && P.name(of: 61, naming: .italian) == "Do♯")
        #expect(P.name(of: 61, naming: .english, usesFlats: true) == "D♭" && P.name(of: 70, naming: .italian, usesFlats: true) == "Si♭")
        var o = PitchOverlay(step: 0.02, midi: Array(repeating: 69, count: 50))
        o.tuning = 442
        #expect(abs(P.reading(o.pitch(at: 0.1)!).cents + 7.85) < 0.05)
        o.tuning = 440; o.transpose = 2
        #expect(P.reading(o.pitch(at: 0.1)!).note == 71 && o.accuracy() == 1)
    }

    @Test func overlayIsATextLayerAndSurvivesCuts() throws {
        var o = PitchOverlay(step: 0.02, midi: Array(repeating: 60, count: 100) + Array(repeating: 64, count: 100))
        o.showsCurve = true
        var text = TextContent(string: "Nota", style: TextStyle())
        text.pitch = o
        let clip = Clip(content: .text(text), start: s(1), duration: s(4))
        #expect(clip.textState(at: s(2))?.frame.string == "Do" && clip.textState(at: s(4))?.frame.string == "Mi")
        #expect(clip.textState(at: s(2))?.frame.cents == 0 && clip.textState(at: s(2))?.frame.curve?.last == 0)
        let (_, right) = try clip.split(atLocal: s(1.5))
        #expect(right.textState(at: s(2.6))?.frame.string == "Do" && right.textState(at: s(3.5))?.frame.string == "Mi")
    }
}

@Suite struct TextAnimationTests {
    private func clip(_ animation: TextStyle.Animation, _ string: String = "Ciao a tutti", seconds: Double = 3) -> Clip {
        var style = TextStyle(); style.animation = animation
        return Clip(content: .text(.init(string: string, style: style)), duration: s(seconds))
    }

    /// Qualunque animazione, a metà clip, lascia il testo leggibile, intero e al suo posto.
    @Test(arguments: TextStyle.Animation.allCases) func settles(animation: TextStyle.Animation) throws {
        let c = clip(animation)
        for i in 0...60 {
            let state = try #require(c.textState(at: s(3 * Double(i) / 60)))
            #expect(state.motion.scale > 0 && state.motion.scale < 2 && (0...1).contains(state.motion.opacity))
            #expect(state.frame.string.count == 12 && (0...12).contains(state.frame.visibleCharacters))
        }
        let middle = c.textState(at: s(2.1))!
        #expect(middle.frame.string == "Ciao a tutti" && middle.frame.visibleCharacters == 12 && middle.motion.opacity > 0.5)
        #expect(abs(middle.motion.offset.x) < 0.01 && abs(middle.motion.offset.y) < 0.01 && abs(middle.motion.rotation) < 0.03)
    }

    @Test func wordsAndDecoding() {
        #expect(clip(.words).textState(at: s(0.1))!.frame.visibleCharacters == 4)
        #expect(clip(.words).textState(at: s(0.3))!.frame.visibleCharacters == 6)
        let coded = Clip.scrambled("Ciao, tu", solved: 2, tick: 3)
        #expect(coded.hasPrefix("Ci") && coded.count == 8 && Array(coded)[4] == "," && Array(coded)[5] == " " && coded != "Ciao, tu")
        #expect(Set(TextStyle.presets.map(\.name)).count == TextStyle.presets.count)
    }
}

@Suite struct VersionAndPortfolioTests {
    @Test func versionsRestoreAndProtectFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var p = Project(name: "Prova")
        var asset = MediaAsset(kind: .video, name: "v", relativePath: "media/v.mov", duration: s(5), hasAudio: false)
        asset.proxyPath = "media/derivato-1.mov"
        p.media[asset.id] = asset
        p.appendToMain(Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: s(5)))), duration: s(5)))
        try await store.save(p)
        try await store.saveVersion(p, name: "Prima", date: Date(timeIntervalSince1970: 100))
        let old = p
        p.media[asset.id]?.proxyPath = nil
        p.tracks[0].clips = []
        try await store.saveVersion(p, name: "Dopo", date: Date(timeIntervalSince1970: 200))
        try Data([1]).write(to: store.folder(p.id).appendingPathComponent("media/derivato-1.mov"))
        await store.removeUnusedDerived(of: p)
        #expect(FileManager.default.fileExists(atPath: store.folder(p.id).appendingPathComponent("media/derivato-1.mov").path))
        let list = await store.versions(of: p.id)
        #expect(list.map(\.name) == ["Dopo", "Prima"])
        let back = try await store.version(list[1].id, of: p.id)
        #expect(back == old)
        try await store.deleteVersion(list[1].id, of: p.id)
        await store.removeUnusedDerived(of: p)
        #expect(!FileManager.default.fileExists(atPath: store.folder(p.id).appendingPathComponent("media/derivato-1.mov").path))
        // La copia di un progetto conserva le versioni, ma con la propria identità.
        let copy = try await store.duplicate(p.id)
        let copied = await store.versions(of: copy)
        #expect(try await store.version(copied[0].id, of: copy).id == copy)
    }

    @Test func pageIsSafeAndComplete() async throws {
        #expect(Portfolio.safe("javascript:alert(1)") == nil && Portfolio.safe("data:text/html,x") == nil && Portfolio.safe("ciao") == nil)
        #expect(Portfolio.safe("instagram.com/me") == "https://instagram.com/me" && Portfolio.safe("io@posta.it") == "mailto:io@posta.it")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = PortfolioStore(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let video = root.appendingPathComponent("Il mio video.MP4")
        try Data([1, 2]).write(to: video)
        try await store.add(video: video, poster: Data([3]), title: "<script>Uno</script> & \"due\"", width: 1080, height: 1920)
        var page = await store.load()
        page.name = "Nome"; page.links = [.init(title: "Male", address: "javascript:x"), .init(title: "Bene", address: "esempio.it")]
        try await store.save(page)
        let html = try String(contentsOf: store.site.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(!html.contains("<script") && !html.contains("javascript") && html.contains("https://esempio.it") && html.contains("class=\"alto\""))
        #expect(FileManager.default.fileExists(atPath: store.videos.appendingPathComponent(page.items[0].video).path))
        page.items = []
        try await store.save(page)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.videos.path).isEmpty)
    }
}
