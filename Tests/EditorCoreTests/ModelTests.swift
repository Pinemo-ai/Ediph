import Foundation
import Testing
@testable import EditorCore

private func photo(_ i: Int) -> ModelMedia {
    .init(MediaAsset(kind: .image, name: "\(i)", relativePath: "media/\(i).jpg", duration: .zero, hasAudio: false), aspect: [0.75, 1.5, 1, 0.5625][i % 4])
}
private func video(_ i: Int, _ seconds: Double = 20) -> ModelMedia {
    .init(MediaAsset(kind: .video, name: "v\(i)", relativePath: "media/\(i).mov", duration: .init(seconds: seconds), hasAudio: true), aspect: 1.7778)
}

@Suite struct ModelTests {
    @Test func theCollectionIsComplete() {
        let all = EditModel.all
        #expect(all.count >= 50 && Set(all.map(\.id)).count == all.count && Set(all.map(\.name)).count == all.count)
        #expect(Set(all.map(\.category)) == Set(EditModel.Category.allCases))
        for m in all {
            #expect(m.seconds >= 5 && m.seconds <= 32, "\(m.name) \(m.seconds)")
            #expect(m.look == nil || Look.named(m.look!) != nil, "\(m.name)")
            #expect(m.captions.count <= m.slots && m.titles.allSatisfy { $0.from < m.slots && $0.to < m.slots } && m.sounds.keys.allSatisfy { $0 < m.slots }, "\(m.name)")
            let fonts = Set(FontInfo.included.flatMap(\.fonts).map(\.id))
            for name in m.titles.map(\.style) + (m.captions.isEmpty ? [] : [m.captionStyle]) {
                let s = EditModel.style(name)
                #expect(s != TextStyle() && (s.font == nil || fonts.contains(s.font!)), "\(m.name) \(name)")
            }
        }
        #expect(all.filter(\.isFree).count >= 18)
    }

    @Test func cutsFallOnTheBeat() throws {
        for m in EditModel.all {
            let p = try Project.make(m, name: "p", media: (0..<m.slots).map(photo))
            let main = p.tracks[0].clips
            #expect(main.count == m.slots, "\(m.name)")
            var beat = 0.0
            for (i, clip) in main.enumerated() {
                #expect(abs(clip.start.seconds - beat * 60 / m.bpm) < 0.002, "\(m.name) \(i)")
                beat += m.beats[i]
            }
            #expect(abs(p.duration.seconds - m.seconds) < 0.002, "\(m.name) \(p.duration.seconds) \(m.seconds)")
        }
    }

    @Test func nothingShowsBlackEdges() throws {
        let canvas = Vec2(1080, 1920)
        for m in EditModel.all where m.layout == .full {
            let items = (0..<m.slots).map(photo), p = try Project.make(m, name: "p", media: items)
            for (i, clip) in p.tracks[0].clips.enumerated() {
                let size = Vec2(1000 * items[i].aspect, 1000)
                for k in 0...8 {
                    let time = clip.start + clip.duration.scaled(by: Double(k) / 8)
                    let map = try #require(clip.canvasToSourceUV(at: time, sourceSize: size, preferred: .identity, canvasSize: canvas))
                    for c in [Vec2(0, 0), Vec2(1, 0), Vec2(0, 1), Vec2(1, 1)] {
                        let uv = map.apply(c)
                        #expect(uv.x > -0.002 && uv.x < 1.002 && uv.y > -0.002 && uv.y < 1.002, "\(m.name) \(i) \(k) \(uv)")
                    }
                }
            }
        }
    }

    /// La finestra ritagliata nella foto deve cadere esattamente dentro la carta.
    @Test func photosSitInsideTheirCards() throws {
        let canvas = Vec2(1080, 1920)
        for m in EditModel.all {
            guard case .card = m.layout else { continue }
            let items = (0..<m.slots).map(photo), p = try Project.make(m, name: "p", media: items)
            let cards = p.tracks.flatMap(\.clips).compactMap { c -> (Clip, Paper.Card, Vec2)? in
                guard case .sticker(let n) = c.content, case .card(let k, let w, let h)? = Paper(name: n) else { return nil }
                return (c, k, Vec2(w, h))
            }
            #expect(cards.count == m.slots)
            for (i, (paper, kind, size)) in cards.enumerated() {
                let photo = try #require(p.tracks.flatMap(\.clips).first { $0.linkID == paper.linkID && $0.id != paper.id })
                let border = Paper.border(kind), time = paper.start + paper.duration.scaled(by: 0.8)
                let full = Vec2((size.x + 2 * border.side * size.x) * 1080, (size.y + (border.top + border.bottom) * size.x) * 1080)
                let toCard = try #require(paper.canvasToSourceUV(at: time, sourceSize: full, preferred: .identity, canvasSize: canvas, native: true))
                let toPhoto = try #require(photo.canvasToSourceUV(at: time, sourceSize: Vec2(1000 * items[i].aspect, 1000), preferred: .identity, canvasSize: canvas)?.inverse)
                let w = photo.value(.mask, "w", at: time), h = photo.value(.mask, "h", at: time)
                #expect(w <= 0.5001 && h <= 0.5001)
                let corner = toCard.apply(toPhoto.apply(Vec2(0.5 - w, 0.5 - h)))
                #expect(abs(corner.x * full.x - border.side * size.x * 1080) < 1.5 && abs(corner.y * full.y - border.top * size.x * 1080) < 1.5, "\(m.name) \(corner)")
            }
        }
    }

    @Test func fewVideosAndCustomTextsWork() throws {
        for m in EditModel.all {
            let p = try Project.make(m, name: "p", media: [video(0), video(1, 1.2)], texts: m.texts.map { _ in "Prova" })
            #expect(!p.tracks[0].clips.isEmpty && p.tracks.flatMap(\.clips).allSatisfy { $0.duration > .zero && $0.start >= .zero }, "\(m.name)")
            let strings = p.tracks.flatMap(\.clips).compactMap { c -> String? in if case .text(let t) = c.content { return t.string } else { return nil } }
            #expect(strings.allSatisfy { $0 == "Prova" })
            for c in p.tracks.flatMap(\.clips) {
                guard let r = c.media, let a = p.media[r.assetID], a.kind == .video else { continue }
                #expect(r.sourceRange.start >= .zero && r.sourceRange.end <= a.duration + .init(ticks: 2), "\(m.name)")
            }
            // Decodificatori: mai più di quattro video insieme oltre alla base, salvo le griglie.
            if case .grid = m.layout { continue }
            #expect(p.renderSegments().allSatisfy { s in s.items.flatMap(\.clips).filter { $0.media != nil }.count <= 6 }, "\(m.name)")
        }
    }

    @Test func plansSeeOneFeature() throws {
        for m in EditModel.all {
            var p = try Project.make(m, name: "p", media: [photo(0)])
            #expect(p.proFeatures == (m.isFree ? [] : [.models]), "\(m.name) \(p.proFeatures)")
            // Aggiungere altro di Pro conta comunque.
            p.tracks[0].clips[0].blend = .multiply
            #expect(p.proFeatures.contains(.blend))
            #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        }
    }

    @Test func particlesStayReasonable() {
        for air in AirEffect.allCases {
            #expect(AirEffect(name: air.name) == air)
            for t in [0, 0.4, 3.3, 27.9] {
                let list = air.particles(at: t, height: 1.78)
                #expect(list.count <= 240 && list.allSatisfy { $0.opacity >= 0 && $0.opacity <= 1 && $0.x > -0.2 && $0.x < 1.2 && $0.y > -0.25 && $0.y < 1.25 && $0.size > 0 }, "\(air) \(t)")
            }
        }
        let paper = Paper.card(.tape, width: 0.6, height: 0.725)
        #expect(Paper(name: paper.name) == paper && Paper(name: "fondo.wine") == .ground(.wine) && Paper(name: "carta.x.1.1") == nil)
    }

    @Test func soundsAreCleanAndOnTime() {
        for e in SoundMaker.Effect.allCases {
            let x = SoundMaker.effect(e)
            #expect(abs(Double(x.count) / SoundMaker.rate - e.seconds) < 0.01 && x.allSatisfy { $0.isFinite && abs($0) <= 0.81 } && abs(x.last!) < 0.05, "\(e)")
        }
        for g in SoundMaker.Groove.allCases {
            #expect(g.kick.count == 16 && g.snare.count == 16 && g.hat.count == 16 && g.melody.count == 16)
            let x = SoundMaker.groove(g, bpm: 120, seconds: 2.5)
            #expect(x.count == Int(2.5 * SoundMaker.rate) && x.allSatisfy { $0.isFinite && abs($0) <= 0.83 } && abs(x.last!) < 0.01, "\(g)")
            let mean = x.reduce(0.0) { $0 + Double($1) } / Double(x.count)
            #expect(abs(mean) < 0.02)
        }
        let file = SoundMaker.wav([0, 1, -1])
        #expect(file.count == 50 && Array(file.suffix(4)) == [0xFF, 0x7F, 0x01, 0x80])
    }
}

@Suite struct SharingTests {
    @Test func aModelTravelsWithoutPersonalContent() throws {
        for m in EditModel.all {
            let items = (0..<m.slots).map(photo)
            var p = try Project.make(m, name: "Mio", media: items)
            let song = MediaAsset(kind: .audio, name: "Canzone", relativePath: "media/canzone.m4a", duration: .init(seconds: 60), hasAudio: true)
            p.media[song.id] = song
            p.tracks.append(Track(kind: .audio, clips: [Clip(content: .media(.init(assetID: song.id, sourceRange: .init(start: .zero, duration: .init(seconds: 3)))), duration: .init(seconds: 3))]))
            let shared = try SharedModel(p, name: "Per te", aspects: Dictionary(uniqueKeysWithValues: items.map { ($0.asset.id, $0.aspect) }))
            let data = try shared.encoded(), text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("Canzone") && !text.contains(".jpg") && !text.contains(".m4a"))
            let back = try SharedModel.decode(data)
            #expect(back == shared && back.slots.count == m.slots && back.groove == m.groove)
            // La forma breve arriva intera, con identificativi nuovi.
            let short = try shared.short(), again = try SharedModel.decodeShort(short)
            #expect(short.count < data.count && again.name == shared.name && again.slots.map(\.aspect) == shared.slots.map(\.aspect) && again.slots[0].assetID != shared.slots[0].assetID)
            #expect(try again.filled(with: items, name: "x").duration == p.duration)
            // Con altre foto, di altre proporzioni, il risultato è lo stesso del modello rifatto da zero.
            let others = (0..<m.slots).map { photo($0 + 1) }
            let filled = try back.filled(with: others, name: "Mio"), direct = try Project.make(m, name: "x", media: others)
            let a = filled.tracks.flatMap(\.clips).filter { $0.media != nil }, b = direct.tracks.flatMap(\.clips).filter { $0.media != nil }
            #expect(a.count == b.count && filled.duration == direct.duration, "\(m.name)")
            for (x, y) in zip(a, b) {
                let t = x.start + x.duration.scaled(by: 0.9), sx = x.transform.scale.value(at: t - x.start), sy = y.transform.scale.value(at: t - y.start)
                #expect(abs(sx - sy) < 1e-6 && abs(x.value(.mask, "w", at: t) - y.value(.mask, "w", at: t)) < 1e-6, "\(m.name) \(sx) \(sy) \(x.start.seconds)")
            }
        }
    }

    @Test func damagedOrHostileFilesAreRefused() throws {
        let p = try Project.make(EditModel.all[0], name: "x", media: [photo(0)])
        var shared = try SharedModel(p, name: "x", aspects: [:])
        #expect(throws: SharedModel.ShareError.self) { try SharedModel.decode(Data("ciao".utf8)) }
        shared.version = 99
        #expect(throws: SharedModel.ShareError.newerVersion) { try SharedModel.decode(shared.encoded()) }
        shared.version = 1
        shared.project.media[shared.slots[0].assetID]?.relativePath = "../../altro/file"
        #expect(throws: SharedModel.ShareError.unreadable) { try SharedModel.decode(shared.encoded()) }
    }
}
