import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

@Suite struct SceneTests {
    private func picture(_ n: String) -> MediaAsset { MediaAsset(kind: .image, name: n, relativePath: "media/\(n)", duration: .zero, hasAudio: false) }

    @Test func scenesFillTheFrameAndStayAligned() throws {
        for scene in AnimatedScene.allCases {
            for (aspect, width, height) in [(0.75, 1080, 1920), (1.5, 1080, 1920), (0.75, 1920, 1080), (1.0, 1080, 1080)] {
                var p = Project(name: "p", canvas: Canvas(width: width, height: height, frameRate: .fps30))
                let photo = picture("a.jpg"), cutout = picture("b.png")
                let id = p.addScene(scene, photo: photo, cutout: cutout, aspect: aspect, title: "Oltre il lago", at: .zero)
                let back = try #require(p.clip(id)), canvas = Vec2(Double(width), Double(height)), size = Vec2(1000 * aspect, 1000)
                let layers = p.tracks.filter { $0.kind == .overlay }.map { $0.clips[0] }
                #expect(p.tracks[0].clips.map(\.id) == [id] && layers.allSatisfy { $0.span == back.span && $0.linkID == back.linkID && $0.linkID != nil })
                for k in 0...20 {
                    let t = s(min(Double(k) * 0.2, 3.99))
                    // Lo sfondo copre sempre tutto: gli angoli del canvas cadono dentro la foto.
                    let map = try #require(back.canvasToSourceUV(at: t, sourceSize: size, preferred: .identity, canvasSize: canvas))
                    for corner in [Vec2(0, 0), Vec2(1, 0), Vec2(0, 1), Vec2(1, 1)] {
                        let uv = map.apply(corner)
                        #expect(uv.x > -1e-6 && uv.x < 1 + 1e-6 && uv.y > -1e-6 && uv.y < 1 + 1e-6, "\(scene) \(t.seconds)")
                    }
                }
                // Il soggetto intero è sempre il livello più alto, e a scena finita sta al suo posto.
                let top = try #require(layers.last)
                #expect(top.media?.assetID == cutout.id && top.transform.position.value(at: s(3.9)) == .zero && top.opacity.value(at: s(2)) == 1)
            }
        }
    }

    @Test func titlePassesBehindTheSubject() {
        for scene in AnimatedScene.allCases where scene.hasTitle {
            var p = Project(name: "p")
            p.addScene(scene, photo: picture("a"), cutout: picture("b"), aspect: 0.75, title: "Ciao", at: .zero)
            let kinds = p.tracks.dropFirst().map { track -> Bool in if case .text = track.clips[0].content { return true } else { return false } }
            #expect(kinds == [true, false])
        }
    }

    @Test func scenesFitIntoAnExistingEdit() throws {
        var p = Project(name: "p")
        let video = MediaAsset(kind: .video, name: "v", relativePath: "v.mov", duration: s(20), hasAudio: true)
        p.media[video.id] = video
        for _ in 0..<2 { p.appendToMain(Clip(content: .media(.init(assetID: video.id, sourceRange: .init(start: .zero, duration: s(5)))), duration: s(5))) }
        let id = p.addScene(.echo, photo: picture("a"), cutout: picture("b"), aspect: 0.75, title: "", at: s(3))
        let clip = try #require(p.clip(id))
        #expect(p.tracks[0].clips.count == 3 && p.duration == s(14))
        #expect(p.tracks.filter { $0.kind == .overlay }.count == 4 && p.tracks.flatMap(\.clips).filter { $0.linkID == clip.linkID }.allSatisfy { $0.start == clip.start })
        // Eliminando lo sfondo spariscono anche i suoi livelli.
        try p.rippleDelete(id)
        #expect(p.duration == s(10) && p.tracks.flatMap(\.clips).count == 2)
    }

    @Test func aSceneIsASingleProFeature() {
        for scene in AnimatedScene.allCases {
            var p = Project(name: "p")
            p.addScene(scene, photo: picture("a"), cutout: picture("b"), aspect: 0.75, title: "Ciao", at: .zero)
            #expect(p.proFeatures == [.scenes], "\(scene) \(p.proFeatures)")
        }
    }
}
