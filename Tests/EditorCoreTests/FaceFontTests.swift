import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }
private func face(_ t: Double, _ x: Double, _ y: Double = 0.4, size: Double = 0.1, tilt: Double = 0) -> FaceSample {
    let dx: Double = cos(tilt) * size / 2, dy: Double = sin(tilt) * size / 2
    return FaceSample(time: s(t), left: Vec2(x - dx, y - dy), right: Vec2(x + dx, y + dy))
}

@Suite struct FaceTests {
    @Test func peopleKeepTheirOwnPath() {
        var tracker = FaceTracker()
        for i in 0..<40 {
            let t = Double(i) / 12
            // Due persone che si avvicinano; Vision le elenca in ordine variabile. Una terza passa per un istante.
            var faces = [face(t, 0.2 + t * 0.06), face(t, 0.8 - t * 0.06, size: 0.14)]
            if i % 3 == 0 { faces.reverse() }
            if i == 20 { faces.append(face(t, 0.5, 0.95, size: 0.03)) }
            if i == 10 { faces.removeFirst() }          // un fotogramma mosso
            tracker.add(faces)
        }
        let people = tracker.people()
        #expect(people.count == 2 && people[0][0].size > 0.13)
        #expect(people.allSatisfy { p in zip(p, p.dropFirst()).allSatisfy { abs($0.middle.x - $1.middle.x) < 0.03 } })
    }

    @Test func propFollowsPositionSizeAndTilt() {
        let canvas = Vec2(1080, 1920)
        var clip = Clip(content: .sticker(name: FaceProp.crown.name), start: s(2), duration: s(2))
        // Il volto si sposta, si avvicina e si inclina. L'inclinazione è in pixel, non in frazioni.
        func at(_ u: Double) -> FaceSample {
            let size: Double = 0.1 + 0.1 * u, tilt: Double = 0.5 * u, x: Double = 0.3 + 0.3 * u
            let dx: Double = cos(tilt) * size / 2, dy: Double = sin(tilt) * size / 2 * 1080 / 1920
            return FaceSample(time: s(2 + 2 * u), left: Vec2(x - dx, 0.5 - dy), right: Vec2(x + dx, 0.5 + dy))
        }
        clip.wear(.crown, path: (0...24).map { at(Double($0) / 24) }, canvas: canvas)
        let box = FaceProp.crown.box
        for u in [0.25, 0.5, 0.75] {
            let t = s(2 * u), unit: Double = (0.1 + 0.1 * u) * 1080, tilt: Double = 0.5 * u
            #expect(abs(clip.transform.rotation.value(at: t) - tilt) < 0.03)
            #expect(abs(clip.transform.scale.value(at: t) * 1080 * FaceProp.baseWidth / box.width - unit) < unit * 0.04)
            // Il centro degli occhi, riportato dal centro del disegno, cade dove sono gli occhi.
            let p = clip.transform.position.value(at: t), o = Vec2(box.center.x * unit, box.center.y * unit)
            let x: Double = (p.x + 0.5) * 1080 - (o.x * cos(tilt) - o.y * sin(tilt)), y: Double = (p.y + 0.5) * 1920 - (o.x * sin(tilt) + o.y * cos(tilt))
            #expect(abs(x - (0.3 + 0.3 * u) * 1080) < 12 && abs(y - 960) < 12)
        }
        #expect(!clip.opacity.isAnimated && clip.transform.position.keyframes.count < 20)

        // Volto nascosto per un secondo: l'accessorio sparisce e poi torna.
        clip.wear(.crown, path: [face(2, 0.5), face(2.1, 0.5), face(2.2, 0.5), face(3.4, 0.5), face(3.5, 0.5)], canvas: canvas)
        #expect(clip.opacity.value(at: s(0.1)) == 1 && clip.opacity.value(at: s(0.8)) == 0 && clip.opacity.value(at: s(1.45)) == 1)
    }

    @Test func propsAreWellFormed() {
        for prop in FaceProp.allCases {
            #expect(FaceProp(name: prop.name) == prop && EmphasisMark(name: prop.name) == nil)
            let b = prop.box
            #expect(b.width > 0.5 && b.width < 4.5 && b.height > 0.3 && b.height < 5 && prop.shapes.allSatisfy { $0.points.count > 1 }, "\(prop)")
            // Simmetrico rispetto al naso.
            #expect(abs(b.center.x) < 0.08, "\(prop)")
        }
        var p = Project(name: "x")
        p.place(Clip(content: .sticker(name: FaceProp.cat.name), duration: s(1)), onKind: .sticker)
        #expect(p.proFeatures == [.tracking])
    }
}

@Suite struct FontTests {
    /// Una scritta finta: barre verticali di larghezza variabile, con una traversa.
    private func word(_ bars: [Int], bar: Int, scale: Int, dark: Bool, margin: Int) -> (gray: [UInt8], w: Int, h: Int) {
        let w = (bars.reduce(0, +) * 2) * scale + margin * 2, h = 30 * scale + margin * 2
        var g = [UInt8](repeating: dark ? 235 : 30, count: w * h)
        var x = margin
        for b in bars {
            for yy in margin..<(h - margin) { for xx in x..<(x + b * scale) where xx < w { g[yy * w + xx] = dark ? 20 : 240 } }
            x += b * 2 * scale
        }
        for yy in (margin + bar * scale)..<(margin + (bar + 4) * scale) { for xx in margin..<(w - margin - bars.last! * scale) { g[yy * w + xx] = dark ? 20 : 240 } }
        return (g, w, h)
    }
    private func shape(_ w: (gray: [UInt8], w: Int, h: Int)) -> WordShape? { WordShape(gray: w.gray, columns: w.w, rows: w.h) }

    @Test func shapeIgnoresSizeColorAndMargins() throws {
        let a = try #require(shape(word([6, 3, 6, 4], bar: 10, scale: 3, dark: true, margin: 20)))
        let same = try #require(shape(word([6, 3, 6, 4], bar: 10, scale: 7, dark: false, margin: 55)))
        let thin = try #require(shape(word([3, 6, 3, 7], bar: 10, scale: 3, dark: true, margin: 20)))
        let low = try #require(shape(word([6, 3, 6, 4], bar: 22, scale: 3, dark: true, margin: 20)))
        #expect(a.similarity(to: a) > 0.999 && a.similarity(to: same) > 0.93)
        #expect(a.similarity(to: thin) < a.similarity(to: same) - 0.1 && a.similarity(to: low) < a.similarity(to: same) - 0.1)
        #expect(WordShape(gray: [UInt8](repeating: 200, count: 400), columns: 20, rows: 20) == nil)
    }

    @Test func catalogIsConsistent() throws {
        let all = FontInfo.included.flatMap(\.fonts)
        #expect(Set(all.map(\.id)).count == all.count && BasePlan.fonts.isSubset(of: Set(all.map(\.id))))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/RenderEngine/Fonts")
        if let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) {
            #expect(Set(files.filter { $0.hasSuffix(".ttf") }.map { String($0.dropLast(4)) }) == Set(all.map(\.id)))
        }
        var style = TextStyle()
        style.font = "BebasNeue-Regular"
        #expect(!style.needsPro)
        style.font = "Monoton-Regular"
        #expect(style.needsPro)
    }
}
