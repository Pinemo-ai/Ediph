#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

/// Tre clip da 4 s (A, B, C) prese dal centro di un file di 20 s.
private func sample() -> (Project, [Clip.ID]) {
    var p = Project(name: "Test")
    let asset = MediaAsset(kind: .video, name: "a", relativePath: "media/a.mov", duration: s(20), hasAudio: true)
    p.media[asset.id] = asset
    let clips = (0..<3).map { _ in
        Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: s(8), duration: s(4)))), duration: s(4))
    }
    clips.forEach { p.appendToMain($0) }
    return (p, clips.map(\.id))
}

@Suite struct TimeTests {
    @Test func frameRatesAreExact() {
        for (n, d) in [(24, 1), (25, 1), (30, 1), (50, 1), (60, 1), (120, 1),
                       (24_000, 1001), (30_000, 1001), (60_000, 1001), (120_000, 1001)] as [(Int64, Int64)] {
            #expect(Int64(MediaTime.timescale) * d % n == 0)
        }
        #expect(MediaTime.timescale % 44_100 == 0 && MediaTime.timescale % 48_000 == 0)
        // 100.000 fotogrammi a 29,97: nessuna deriva.
        let f = FrameRate.fps2997.frameDuration
        #expect(MediaTime(ticks: f.ticks * 100_000).rounded(to: .fps2997).ticks == f.ticks * 100_000)
    }
}

@Suite struct AnimationTests {
    @Test func bezier() {
        let e = Easing.easeInOut
        #expect(e.apply(0) == 0 && abs(e.apply(1) - 1) < 1e-6)
        #expect(abs(e.apply(0.5) - 0.5) < 1e-6)
        #expect(e.apply(0.25) < 0.25)
        var last = -1.0
        for i in 0...1000 {
            let v = Easing.bezier(x1: 1, y1: 0, x2: 0, y2: 1).apply(Double(i) / 1000)   // caso peggiore
            #expect(v >= last - 1e-6)
            last = v
        }
    }
    @Test func keyframes() {
        var a = Animatable(5.0)
        a.set(7, at: s(1))
        #expect(!a.isAnimated && a.base == 7)
        a.setKeyframe(0, at: s(0), easing: .linear)
        a.setKeyframe(10, at: s(2), easing: .linear)
        #expect(a.value(at: s(-1)) == 0 && a.value(at: s(9)) == 10)
        #expect(abs(a.value(at: s(0.5)) - 2.5) < 1e-9)
        a.set(4, at: s(1))
        #expect(a.keyframes.count == 3 && a.value(at: s(1)) == 4)
    }
    @Test func speedCurve() {
        let c = SpeedCurve(points: [.init(0, 1), .init(0.5, 4), .init(1, 1)])
        #expect(abs(c.average - 2.5) < 1e-9)
        let (l, r) = c.split(at: 0.3)
        #expect(abs(0.3 * l.average + 0.7 * r.average - c.average) < 1e-9)
    }
}

@Suite struct EditingTests {
    @Test func splitKeepsContentAndDuration() throws {
        var (p, id) = sample()
        try p.update(id[1]) { $0.opacity = Animatable(1, keyframes: [.init(time: .zero, value: 0), .init(time: s(4), value: 1)]) }
        let before = p.clip(id[1])!
        let right = try p.split(id[1], at: s(5.5))
        let a = p.clip(id[1])!, b = p.clip(right)!
        #expect(p.duration == s(12) && a.duration == s(1.5) && b.start == s(5.5))
        #expect(a.media!.sourceRange.end == b.media!.sourceRange.start)
        // La curva di opacità non cambia aspetto.
        for t in stride(from: 4.0, to: 8.0, by: 0.1) {
            let old = before.opacity.value(at: s(t) - before.start)
            let c = t < 5.5 ? a : b
            #expect(abs(c.opacity.value(at: s(t) - c.start) - old) < 1e-6)
        }
        #expect(throws: EditError.outsideClip) { try p.split(id[0], at: s(11)) }
    }

    @Test func rippleDeleteClosesGap() throws {
        var (p, id) = sample()
        try p.rippleDelete(id[1])
        #expect(p.duration == s(8) && p.clip(id[2])!.start == s(4))
    }

    @Test func trimIsLimitedByMaterial() throws {
        var (p, id) = sample()
        try p.trimEnd(id[0], by: s(100))             // file di 20 s, la clip parte da 8
        #expect(p.clip(id[0])!.duration == s(12))
        #expect(p.clip(id[1])!.start == s(12))
        try p.trimStart(id[0], by: s(-100))
        #expect(p.clip(id[0])!.media!.sourceRange == .init(start: .zero, duration: s(20)))
        try p.trimEnd(id[0], by: s(-100))
        #expect(p.clip(id[0])!.duration == p.canvas.frameRate.frameDuration)
    }

    @Test func transitionsOverlap() throws {
        var (p, id) = sample()
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        #expect(p.clip(id[1])!.start == s(3) && p.duration == s(11))
        try p.setTransition(.init(kind: .glitch, duration: s(99)), into: id[2])
        #expect(p.clip(id[2])!.transitionIn!.duration == s(2))      // metà clip
        #expect(throws: EditError.incompatibleTrack) {
            try p.setTransition(.init(kind: .slide, duration: s(1)), into: id[0])
        }
    }

    @Test func lCutFollowsVideo() throws {
        var (p, id) = sample()
        let audio = try p.detachAudio(id[1])
        try p.trimEnd(audio, by: s(1))                // L: l'audio di B prosegue sotto C
        #expect(p.clip(audio)!.span == .init(start: s(4), duration: s(5)))
        #expect(p.clip(id[1])!.duration == s(4))
        try p.trimStart(audio, by: s(-1))             // J: l'audio di B anticipa sotto A
        #expect(p.clip(audio)!.start == s(3))
        try p.rippleDelete(id[0])                     // B arretra di 4 s: l'anticipo non ha più spazio
        let v = p.clip(id[1])!, a = p.clip(audio)!
        #expect(v.start == .zero && a.start == .zero && a.duration == s(5))
        #expect(v.sourceTime(atLocal: s(2)) == a.sourceTime(atLocal: s(2)))
    }

    /// Dopo qualsiasi taglio di testa, immagine e suono dello stesso istante restano allineati.
    @Test func headTrimKeepsSync() throws {
        var (p, id) = sample()
        let audio = try p.detachAudio(id[1])
        try p.trimStart(id[1], by: s(1))
        let v = p.clip(id[1])!, a = p.clip(audio)!
        #expect(v.start == s(4))
        #expect(v.sourceTime(atLocal: s(6) - v.start) == a.sourceTime(atLocal: s(6) - a.start))
    }

    @Test func linkedSplit() throws {
        var (p, id) = sample()
        let audio = try p.detachAudio(id[1])
        let right = try p.split(id[1], at: s(6))
        #expect(p.clip(audio)!.duration == s(2))
        try p.rippleDelete(right)
        #expect(p.tracks.flatMap(\.clips).count == 4 && p.duration == s(10))
    }

    @Test func moveReordersAndFindsFreeTrack() throws {
        var (p, id) = sample()
        try p.move(id[0], to: s(9))
        #expect(p.tracks[0].clips.map(\.id) == [id[1], id[2], id[0]])
        let t1 = Clip(content: .text(.init(string: "uno")), start: s(0), duration: s(2))
        let t2 = Clip(content: .text(.init(string: "due")), start: s(5), duration: s(2))
        p.place(t1, onKind: .text)
        p.place(t2, onKind: .text)
        #expect(p.tracks.count == 2)
        try p.move(t2.id, to: s(1))
        #expect(p.tracks.count == 3 && p.clip(t2.id)!.start == s(1))
    }

    @Test func speedChangesDuration() throws {
        var (p, id) = sample()
        try p.setSpeed(.constant(2), for: id[0])
        #expect(p.clip(id[0])!.duration == s(2) && p.clip(id[1])!.start == s(2))
        let ramp = SpeedCurve(points: [.init(0, 1), .init(0.5, 4), .init(1, 1)])
        try p.setSpeed(ramp, for: id[0])
        let c = p.clip(id[0])!, seg = c.speedSegments()
        #expect(abs(c.duration.seconds - 1.6) < 1e-6)
        #expect(seg.first!.source.start == s(8) && seg.last!.source.end == s(12))
        for (x, y) in zip(seg, seg.dropFirst()) {
            #expect(x.source.end == y.source.start && x.target.end == y.target.start)
        }
    }

    @Test func lockedTrack() throws {
        var (p, id) = sample()
        p.tracks[0].isLocked = true
        #expect(throws: EditError.trackLocked) { try p.rippleDelete(id[0]) }
    }

    /// 4.000 modifiche casuali: le regole della timeline devono valere sempre.
    @Test func randomEditsKeepInvariants() throws {
        struct RNG: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var rng = RNG(state: 7)
        for _ in 0..<40 {
            var (p, _) = sample()
            let assetID = p.media.keys.first!
            for _ in 0..<100 {
                let all = p.tracks.flatMap(\.clips)
                guard let c = all.randomElement(using: &rng) else { break }
                let d = s(Double.random(in: -5...5, using: &rng)).rounded(to: p.canvas.frameRate)
                switch Int.random(in: 0..<9, using: &rng) {
                case 0: _ = try? p.split(c.id, at: c.start + c.duration.scaled(by: 0.4))
                case 1: try? p.trimStart(c.id, by: d)
                case 2: try? p.trimEnd(c.id, by: d)
                case 3: if all.count > 4 { try? p.rippleDelete(c.id) }
                case 4: try? p.move(c.id, to: c.start + d)
                case 5: _ = try? p.detachAudio(c.id)
                case 6: try? p.setTransition(.init(kind: .slide, duration: s(1)), into: c.id)
                case 7: try? p.setSpeed(SpeedCurve(points: [.init(0, 0.5), .init(1, 3)]), for: c.id)
                default:
                    p.appendToMain(Clip(content: .media(.init(assetID: assetID, sourceRange: .init(start: s(2), duration: s(3)))), duration: s(3)))
                }
                for track in p.tracks {
                    var end = MediaTime.zero
                    for clip in track.clips {
                        #expect(clip.duration > .zero && clip.start >= .zero)
                        if let m = clip.media {
                            #expect(m.sourceRange.start >= .zero && m.sourceRange.end <= s(20) + .init(ticks: 8))
                        }
                        if track.isMagnetic {
                            #expect(clip.start == end - (clip.transitionIn?.duration ?? .zero))
                        } else {
                            #expect(clip.start >= end)
                        }
                        end = clip.span.end
                    }
                }
                let seg = p.renderSegments()
                #expect(seg.first?.span.start == .zero && seg.last?.span.end == p.duration)
                for (x, y) in zip(seg, seg.dropFirst()) { #expect(x.span.end == y.span.start) }
            }
        }
    }
}

@Suite struct RenderPlanTests {
    @Test func segments() throws {
        var (p, id) = sample()
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        p.place(Clip(content: .adjustment, start: s(2), duration: s(2)), onKind: .adjustment)
        let seg = p.renderSegments()
        let mid = seg.first { $0.span.contains(s(3.5)) }!
        guard case .transition(let a, let b, _) = mid.items[0], case .adjustment = mid.items[1] else {
            Issue.record("attesi transizione + regolazione"); return
        }
        #expect(a.id == id[0] && b.id == id[1])
    }

    @Test func lanes() throws {
        var (p, id) = sample()
        #expect(Set(LaneAllocator.allocate(p.tracks[0].clips).values).count == 1)
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        #expect(Set(LaneAllocator.allocate(p.tracks[0].clips).values).count == 2)
    }

    /// Video verticale da iPhone: buffer 1920x1080 con rotazione di 90 gradi allegata.
    @Test func portraitVideoFillsVerticalCanvas() {
        let clip = Clip(content: .adjustment, duration: s(1))
        let rot = Affine(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let m = clip.canvasToSourceUV(at: .zero, sourceSize: Vec2(1920, 1080), preferred: rot, canvasSize: Vec2(1080, 1920))!
        func near(_ a: Vec2, _ b: Vec2) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }
        #expect(near(m.apply(Vec2(0, 0)), Vec2(0, 1)))       // alto-sinistra <- basso-sinistra del buffer
        #expect(near(m.apply(Vec2(1, 0)), Vec2(0, 0)))
        #expect(near(m.apply(Vec2(0.5, 0.5)), Vec2(0.5, 0.5)))
    }

    @Test func audioCrossfade() throws {
        var (p, id) = sample()
        try p.setTransition(.init(kind: .dissolve, duration: s(1)), into: id[1])
        let out = p.clip(id[0])!.volumeRamps(fadeOut: s(1)), into = p.clip(id[1])!.volumeRamps()
        #expect(out.first!.from == 1 && out.last!.to == 0 && into.first!.from == 0 && into.last!.to == 1)
        let half = out.first { $0.span.contains(s(3.5)) }!
        #expect(abs(half.from - 0.5) < 0.06)
        for (x, y) in zip(out, out.dropFirst()) { #expect(x.span.end == y.span.start) }
    }

    @Test func gradeEditDoesNotRebuild() throws {
        var (p, id) = sample()
        let key = p.structureKey
        try p.update(id[0]) { $0.effects = [Effect(kind: .colorGrade, parameters: ["exposure": .init(1)])] }
        #expect(p.structureKey == key && p.clip(id[0])!.colorGrade(at: .zero).exposure == 1)
        try p.trimEnd(id[0], by: s(-1))
        #expect(p.structureKey != key)
    }
}

@Suite struct LayoutTests {
    @Test func hitTestAndSnap() {
        let (p, id) = sample()
        let l = TimelineLayout(pointsPerSecond: 100)
        #expect(l.hitTest(CGPoint(x: 450, y: 10), in: p, selection: nil) == .clip(id[1]))
        #expect(l.hitTest(CGPoint(x: 392, y: 10), in: p, selection: id[1]) == .trimStart(id[1]))
        #expect(l.hitTest(CGPoint(x: 810, y: 10), in: p, selection: id[1]) == .trimEnd(id[1]))
        #expect(l.hitTest(CGPoint(x: 5000, y: 10), in: p, selection: id[1]) == .empty)
        #expect(l.snapDelta(edges: [s(4.05)], targets: [s(4), s(8)]) == s(4) - s(4.05))
        #expect(l.snapDelta(edges: [s(4.5)], targets: [s(4), s(8)]) == nil)
        #expect(TimelineLayout(pointsPerSecond: 20).rulerStep() == 5)
    }
}

@Suite struct StoreTests {
    @Test func roundTripBackupAndSchema() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root, autosaveDelay: .milliseconds(20))
        var (p, id) = sample()
        try p.setTransition(.init(kind: .glitch, duration: s(0.5)), into: id[1])
        p.place(Clip(content: .text(.init(string: "Ciao")), start: s(1), duration: s(2)), onKind: .text)
        try await store.save(p)
        #expect(try await store.load(p.id) == p)

        var q = p
        q.name = "Seconda"
        await store.scheduleSave(p)
        await store.scheduleSave(q)
        try await Task.sleep(for: .milliseconds(400))
        #expect(try await store.load(p.id).name == "Seconda")

        let file = store.folder(p.id).appendingPathComponent("project.json")
        try Data("rotto".utf8).write(to: file)
        #expect(try await store.load(p.id) == p)              // riparte dal backup

        try Data(#"{"schemaVersion":99}"#.utf8).write(to: file)
        await #expect(throws: StoreError.newerSchema(99)) { try await store.load(p.id) }
    }

    @Test func undoRedo() {
        var h = History(1)
        h.commit(2); h.commit(2); h.commit(3)
        h.undo()
        #expect(h.present == 2)
        h.undo()
        #expect(h.present == 1 && !h.canUndo)
        h.redo(); h.commit(9)
        #expect(h.present == 9 && !h.canRedo)
    }
}
