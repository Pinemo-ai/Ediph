import Foundation
import Testing
@testable import EditorCore

private func s(_ x: Double) -> MediaTime { .init(seconds: x) }

/// Parole a ritmo regolare; "/" è una pausa di un secondo.
private func speech(_ text: String) -> [TextContent.Word] {
    var t = 0.0, words: [TextContent.Word] = []
    for part in text.split(separator: " ") {
        if part == "/" { t += 1; continue }
        words.append(.init(text: String(part), span: .init(start: s(t), duration: s(0.25))))
        t += 0.3
    }
    return words
}
private func kept(_ text: String) -> String {
    let words = speech(text), gone = Script.words(in: Script.retakes(in: words))
    return words.enumerated().filter { !gone.contains($0.offset) }.map(\.element.text).joined(separator: " ")
}

@Suite struct RetakeTests {
    @Test func keepsTheLastAttempt() {
        #expect(kept("Oggi vi parlo del nuo / Oggi vi parlo del nuovo telefono / che costa poco") == "Oggi vi parlo del nuovo telefono che costa poco")
        // Tre tentativi, con un mozzicone in mezzo.
        #expect(kept("Ciao a tutti sono / no aspetta / Ciao a tutti sono Marco / Ciao a tutti sono Marco e oggi cuciniamo")
            == "Ciao a tutti sono Marco e oggi cuciniamo")
        #expect(kept("oggi vi parlo oggi vi parlo di cucina") == "oggi vi parlo di cucina")
        // Un blocco di due frasi rifatto per intero.
        #expect(kept("Prima tagliate le verdure sottili / Poi scaldate bene la padella / Prima tagliate le verdure molto sottili / Poi scaldate bene la padella grande")
            == "Prima tagliate le verdure molto sottili Poi scaldate bene la padella grande")
    }

    @Test func leavesGoodSpeechAlone() {
        for text in ["Prendete la farina e il sale / Prendete anche due uova fresche / mescolate tutto insieme",
                     "Mi piace molto / Mi piace / davvero", "sì sì certo / va bene / va bene",
                     "Il primo passo è facile / Il secondo passo è difficile / Il terzo non lo so"] {
            #expect(Script.retakes(in: speech(text)).isEmpty, "\(text)")
        }
        // Una versione molto più corta non cancella quella completa.
        #expect(Script.retakes(in: speech("Domani andiamo tutti insieme al mare con gli amici / Domani andiamo tutti")).isEmpty)
        // Ripresa a distanza di tempo: è una scelta.
        let far = "Oggi vi parlo di cucina / " + String(repeating: "/ ", count: 25) + "Oggi vi parlo di cucina"
        #expect(Script.retakes(in: speech(far)).isEmpty && Script.retakes(in: []).isEmpty)
    }

    @Test func newVoiceReplacesTheOldOne() throws {
        var p = Project(name: "p")
        func title(_ start: Double) -> Clip { Clip(content: .text(.init(string: "Ciao", style: TextStyle())), start: s(start), duration: s(2)) }
        let a = title(0), b = title(3)
        p.tracks.append(Track(kind: .text, clips: [a, b]))
        func voice(_ id: Clip.ID, _ length: Double, _ name: String) -> MediaAsset {
            var m = MediaAsset(kind: .audio, name: "v", relativePath: "v.caf", duration: s(length), hasAudio: true)
            m.speech = Speech(textID: id, voice: name, rate: 1, pitch: 1)
            return m
        }
        #expect(p.texts(.titles).map(\.id) == [a.id, b.id] && p.texts(.subtitles).isEmpty)
        try p.setSpeech(voice(a.id, 5, "x"))
        #expect(p.clip(a.id)?.duration == s(3))                 // si allunga, ma si ferma dove comincia il testo dopo
        try p.setSpeech(voice(b.id, 1, "x"))
        try p.setSpeech(voice(a.id, 2.5, "y"))
        let sounds = p.tracks.filter { $0.kind == .audio }.flatMap(\.clips)
        #expect(sounds.count == 2 && sounds.compactMap { p.media[$0.media!.assetID]?.speech?.voice }.sorted() == ["x", "y"])
        #expect(p.clip(b.id)?.duration == s(2) && p.proFeatures == [.voices])
        #expect(throws: (any Error).self) { try p.setSpeech(voice(UUID(), 1, "z")) }
    }
}

@Suite struct MarkTests {
    @Test func marksDrawThemselvesInsideTheirBox() {
        for kind in EmphasisMark.Kind.allCases {
            let mark = EmphasisMark(kind, .red)
            #expect(EmphasisMark(name: mark.name) == mark && mark.drawn(progress: 0).isEmpty)
            var last = 0
            for k in 1...10 {
                for variant in 0..<2 {
                    let points = mark.drawn(progress: Double(k) / 10, variant: variant).flatMap { $0 }
                    #expect(points.allSatisfy { $0.x > 0.02 && $0.x < 0.98 && $0.y > 0.02 && $0.y < 0.98 }, "\(kind)")
                    if variant == 0 { #expect(points.count >= last); last = points.count }
                }
            }
            #expect(mark.drawn(progress: 1).count == mark.strokes(variant: 0).count)
        }
        #expect(EmphasisMark(name: "😀") == nil && EmphasisMark(name: "segno.arrow") == nil)
    }

    @Test func markAppearsAndFades() {
        let clip = Clip(content: .sticker(name: EmphasisMark(.circle, .blue).name), start: s(1), duration: s(3))
        #expect(clip.markState(at: s(1))?.progress == 0 && clip.markState(at: s(2))?.progress == 1)
        #expect(clip.markState(at: s(2))?.opacity == 1 && clip.markState(at: s(3.99))!.opacity < 0.1)
        #expect(Clip(content: .sticker(name: "🔥"), duration: s(1)).markState(at: .zero) == nil)
        var image = Clip(content: .adjustment, duration: s(3))
        image.transform.scale = .init(0.4)
        image.popIn()
        #expect(abs(image.transform.scale.value(at: s(1)) - 0.4) < 1e-9 && image.transform.scale.value(at: .zero) < 0.2)
    }
}
