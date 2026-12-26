import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct PlanTests {
    private func video(_ change: (inout Clip) -> Void = { _ in }) -> Project {
        let asset = MediaAsset(kind: .video, name: "a", relativePath: "a.mov", duration: s(100), hasAudio: true)
        var clip = Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: s(10)))), duration: s(10))
        change(&clip)
        return Project(name: "p", media: [asset.id: asset], tracks: [Track(kind: .main, clips: [clip])])
    }

    @Test func baseToolsStayFree() {
        let p = video { clip in
            for kind in BasePlan.effects { clip.editEffect(kind) { $0.parameters["amount"] = .init(1) } }
            clip.editEffect(.colorGrade) {
                $0.parameters = ["exposure": .init(1), "contrast": .init(1.2), "lift.r": .init(0), "gain.b": .init(1)]
            }
            clip.speed = SpeedCurve(points: [.init(0, 2), .init(1, 2)])
            clip.transitionIn = .init(kind: .dissolve, duration: s(1))
        }
        #expect(p.proFeatures.isEmpty)
        #expect(TextStyle.presets.prefix(5).allSatisfy { !$0.style.needsPro } && TextStyle.presets.dropFirst(5).allSatisfy(\.style.needsPro))
        // Le voci gratuite esistono davvero nei pannelli.
        #expect(BasePlan.effects.isSubset(of: Set(EffectInfo.all.map(\.kind))) && BasePlan.effects.count == 6 && BasePlan.transitions.count == 8)
    }

    @Test func proToolsAreRecognised() {
        func check(_ feature: ProFeature, _ change: (inout Clip) -> Void) { #expect(video(change).proFeatures == [feature]) }
        check(.effects) { $0.editEffect(.vhs) { _ in } }
        check(.color) { $0.editEffect(.colorGrade) { $0.parameters["lift.r"] = .init(0.1) } }
        check(.color) { $0.editEffect(.look) { $0.resource = "Pop" } }
        check(.masks) { $0.editEffect(.removeBackground) { _ in } }
        check(.retouch) { $0.editEffect(.retouch) { _ in } }
        check(.speed) { $0.speed = SpeedCurve(points: [.init(0, 1), .init(1, 3)]) }
        check(.blend) { $0.blend = .screen }
        check(.transitions) { $0.transitionIn = .init(kind: .burn, duration: s(1)) }
        #expect(video { $0.blend = .normal }.proFeatures.isEmpty)
    }

    @Test func layersSoundAndSubtitles() {
        var p = video()
        let clip = p.tracks[0].clips[0]
        for _ in 0..<2 { p.tracks.append(Track(kind: .overlay, clips: [clip])) }
        p.tracks.append(Track(kind: .overlay))                       // una traccia vuota non conta
        #expect(p.proFeatures.isEmpty)
        p.tracks.append(Track(kind: .adjustment, clips: [Clip(content: .adjustment, duration: s(5))]))
        #expect(p.proFeatures == [.layers])

        p = video()
        let id = p.media.keys.first!
        p.media[id]?.sound = SoundRecipe()
        #expect(p.proFeatures.isEmpty)
        p.media[id]?.sound = SoundRecipe(equalizer: [3, 0, 0, 0, 0, 0], voiceLevel: 0)
        #expect(p.proFeatures == [.sound, .karaoke])

        p = video()
        func subtitle(_ d: Double) -> Clip { Clip(content: .text(.init(string: "x", isSubtitle: true)), duration: s(d)) }
        p.tracks.append(Track(kind: .text, clips: [subtitle(60)]))
        #expect(p.proFeatures.isEmpty)
        p.tracks[1].clips.append(subtitle(1))
        #expect(p.proFeatures == [.longSubtitles])
    }

    @Test func signatureIsAChoice() throws {
        var p = video()
        #expect(p.showsSignature(isPro: false) && !p.showsSignature(isPro: true))
        p.watermark = false
        #expect(!p.showsSignature(isPro: false))
        p.watermark = true
        #expect(p.showsSignature(isPro: true))
        let again = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(again.watermark == true)

        // Resta tutta dentro l'immagine in ogni formato e non allunga il video.
        for (w, h) in [(1080, 1920), (1920, 1080), (1080, 1080), (1080, 1350)] {
            p.canvas = Canvas(width: w, height: h, frameRate: .fps30)
            let signed = p.signed()
            let clip = signed.tracks.last!.clips[0]
            guard case .text(let text) = clip.content else { Issue.record("manca"); return }
            let half = text.style!.size * 4.4, at = clip.transform.position.value(at: .zero)
            #expect(abs(at.x) + half < 0.5 && abs(at.y) < 0.48 && signed.duration == p.duration && signed.proFeatures == p.proFeatures)
            #expect((at.y < 0) == (h > w))
        }
        #expect(Project(name: "vuoto").signed().tracks.count == 1)
    }

    @Test func advertisingStaysOutOfTheWay() throws {
        var policy = AdPolicy()
        let now = Date(timeIntervalSince1970: 1_800_000_000), project = UUID()
        func later(_ t: Double) -> Date { now.addingTimeInterval(t) }
        // Prima si finisce un video; solo quello guardato per scelta si offre subito.
        #expect(AdPlacement.allCases.filter { policy.allows($0, isPro: false, projects: 9, worked: 999, now: now) } == [.unlock])
        policy.recordExport(of: project)
        #expect(policy.allows(.projectList, isPro: false, projects: 3, now: now) && !policy.allows(.projectList, isPro: false, projects: 2, now: now))
        #expect(AdPlacement.allCases.allSatisfy { !policy.allows($0, isPro: true, projects: 9, worked: 999, now: now) })

        // A tutto schermo: mai due di fila, mai per un'occhiata veloce.
        #expect(policy.allows(.fullScreenAfterExport, isPro: false, now: now) && !policy.allows(.fullScreenLeavingEditor, isPro: false, worked: 20, now: now))
        policy.recordFullScreen(now: now)
        #expect(!policy.allows(.fullScreenLeavingEditor, isPro: false, worked: 500, now: later(100)))
        #expect(policy.allows(.fullScreenLeavingEditor, isPro: false, worked: 500, now: later(200)))
        policy.recordReward(.effects, in: project, now: later(200))
        #expect(!policy.allows(.fullScreenAfterExport, isPro: false, now: later(300)))
        #expect(try JSONDecoder().decode(AdPolicy.self, from: JSONEncoder().encode(policy)) == policy)
    }

    @Test func oneVideoUnlocksOneFeatureInOneProject() {
        var policy = AdPolicy()
        let now = Date(timeIntervalSince1970: 1_800_000_000), a = UUID(), b = UUID()
        policy.recordReward(.effects, in: a, now: now)
        policy.recordReward(.ultraHD, in: a, now: now)
        #expect(policy.unlocked(in: a, now: now) == [.effects, .ultraHD] && policy.unlocked(in: b, now: now).isEmpty)
        policy.recordExport(of: b)
        #expect(policy.unlocked(in: a, now: now) == [.effects, .ultraHD])
        policy.recordExport(of: a)                              // il 4K vale per un file, l'effetto resta
        #expect(policy.unlocked(in: a, now: now) == [.effects])
        #expect(policy.unlocked(in: a, now: now.addingTimeInterval(25 * 3600)).isEmpty)
        for _ in 0..<4 { policy.recordReward(.color, in: a, now: now) }
        #expect(!policy.allows(.unlock, isPro: false, now: now) && policy.allows(.unlock, isPro: false, now: now.addingTimeInterval(90_000)))
    }
}
