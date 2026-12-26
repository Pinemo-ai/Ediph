import Foundation

/// Scene pronte costruite da una sola foto: il soggetto viene staccato dallo sfondo e i due piani
/// si muovono in modo diverso. Nessun servizio esterno: sono livelli e keyframe normali, quindi ogni
/// parte si può ritoccare, spostare o togliere.
public enum AnimatedScene: String, CaseIterable, Hashable, Sendable {
    case depth, spotlight, titleBehind, entrance, echo, cover

    public var title: String {
        switch self {
        case .depth: "Profondità"
        case .spotlight: "Solo il soggetto"
        case .titleBehind: "Titolo dietro"
        case .entrance: "Entrata"
        case .echo: "Eco"
        case .cover: "Copertina"
        }
    }
    public var explanation: String {
        switch self {
        case .depth: "La foto prende volume: lo sfondo si allontana, il soggetto avanza"
        case .spotlight: "Lo sfondo perde colore e nitidezza, il soggetto resta acceso"
        case .titleBehind: "Una scritta grande passa tra il soggetto e lo sfondo"
        case .entrance: "Il soggetto sale dal basso sullo sfondo sfocato"
        case .echo: "Il soggetto lascia una scia di copie che lo raggiungono"
        case .cover: "Sfondo in bianco e nero, soggetto a colori e titolo da rivista"
        }
    }
    public var hasTitle: Bool { self == .titleBehind || self == .cover }
}

extension Project {
    /// Inserisce la scena sulla traccia principale. `cutout` ha le stesse misure di `photo`, con il fondo
    /// trasparente: così i due piani combaciano esattamente.
    ///
    /// `aspect`: larghezza/altezza della foto. Restituisce la clip dello sfondo.
    @discardableResult
    public mutating func addScene(_ scene: AnimatedScene, photo: MediaAsset, cutout: MediaAsset, aspect: Double,
                                  title: String, at time: MediaTime, seconds: Double = 4) -> Clip.ID {
        media[photo.id] = photo
        media[cutout.id] = cutout
        let length = MediaTime(seconds: seconds)
        let fill = Reframe.fillScale(source: aspect, canvas: Double(canvas.width) / Double(canvas.height))
        let out = Easing.bezier(x1: 0.16, y1: 1, x2: 0.3, y2: 1)      // parte deciso e si posa

        func picture(_ asset: MediaAsset, from a: Double, to b: Double) -> Clip {
            var clip = Clip(content: .media(.init(assetID: asset.id, sourceRange: .init(start: .zero, duration: length))), duration: length)
            clip.transform.scale = .init(fill * a, keyframes: [.init(time: .zero, value: fill * a, easing: .linear),
                                                              .init(time: length, value: fill * b, easing: .linear)])
            return clip
        }
        func effect(_ clip: inout Clip, _ kind: Effect.Kind, _ values: [String: Double]) {
            clip.editEffect(kind) { e in for (key, value) in values { e.parameters[key] = .init(value) } }
        }

        var back: Clip, front: [Clip] = []
        switch scene {
        case .depth:
            // Lo sfondo parte già ingrandito: restringendosi non deve scoprire i bordi.
            back = picture(photo, from: 1.16, to: 1.04)
            effect(&back, .blur, ["amount": 0.12])
            front = [picture(cutout, from: 1.04, to: 1.18)]
        case .spotlight:
            back = picture(photo, from: 1.04, to: 1.1)
            effect(&back, .colorGrade, ["saturation": 0, "exposure": -0.7])
            effect(&back, .blur, ["amount": 0.25])
            front = [picture(cutout, from: 1.04, to: 1.1)]
        case .titleBehind:
            back = picture(photo, from: 1.04, to: 1.1)
            effect(&back, .colorGrade, ["exposure": -0.25])
            front = [sceneTitle(title, length: length, y: -0.2, out: out, slides: true), picture(cutout, from: 1.04, to: 1.1)]
        case .entrance:
            back = picture(photo, from: 1.2, to: 1.3)
            effect(&back, .blur, ["amount": 0.5])
            effect(&back, .colorGrade, ["exposure": -0.4])
            var subject = picture(cutout, from: 1.04, to: 1.1)
            subject.transform.position = .init(Vec2(0, 0.9), keyframes: [
                .init(time: .zero, value: Vec2(0, 0.9), easing: out), .init(time: .init(seconds: 0.9), value: .zero, easing: .linear)])
            front = [subject]
        case .echo:
            back = picture(photo, from: 1.1, to: 1.16)
            effect(&back, .colorGrade, ["exposure": -0.8, "saturation": 0.5])
            effect(&back, .blur, ["amount": 0.3])
            // Le copie partono da lontano e arrivano una dopo l'altra sul soggetto.
            for k in stride(from: 3, through: 1, by: -1) {
                var copy = picture(cutout, from: 1.04, to: 1.1)
                let side = Vec2(k % 2 == 0 ? 0.16 * Double(k) : -0.16 * Double(k), 0)
                copy.transform.position = .init(side, keyframes: [
                    .init(time: .zero, value: side, easing: .linear), .init(time: .init(seconds: 0.35 + 0.18 * Double(k)), value: side, easing: out),
                    .init(time: .init(seconds: 1.3 + 0.25 * Double(k)), value: .zero, easing: .linear)])
                copy.opacity = .init(0.5 - 0.11 * Double(k))
                front.append(copy)
            }
            front.append(picture(cutout, from: 1.04, to: 1.1))
        case .cover:
            back = picture(photo, from: 1.08, to: 1.02)
            effect(&back, .colorGrade, ["saturation": 0, "contrast": 1.15])
            front = [sceneTitle(title, length: length, y: -0.34, out: out, slides: false), picture(cutout, from: 1.02, to: 1.08)]
        }

        insertIntoMain(back, at: time)
        let start = clip(back.id)?.start ?? .zero
        let link = UUID()
        // I piani si spostano insieme allo sfondo.
        if let p = path(of: back.id) { tracks[p.track].clips[p.clip].linkID = link; tracks[p.track].clips[p.clip].isScene = true }
        var index = (path(of: back.id)?.track ?? 0) + 1
        for var layer in front {
            layer.start = start
            layer.linkID = link
            layer.isScene = true
            // Una traccia ciascuno, nell'ordine: il titolo deve stare sotto il soggetto.
            tracks.insert(Track(kind: .overlay, clips: [layer]), at: index)
            index += 1
        }
        return back.id
    }

    private func sceneTitle(_ text: String, length: MediaTime, y: Double, out: Easing, slides: Bool) -> Clip {
        var style = TextStyle()
        style.font = slides ? "Anton-Regular" : "PlayfairDisplay-Bold"
        // Il titolo occupa quasi tutta la larghezza, qualunque sia la sua lunghezza.
        style.size = min(0.34, 1.5 / Double(max(text.count, 3)))
        style.hasShadow = false
        style.animation = .none
        var clip = Clip(content: .text(.init(string: slides ? text.uppercased() : text, style: style)), duration: length)
        let side = slides ? Vec2(-0.25, y) : Vec2(0, y + 0.04)
        clip.transform.position = .init(side, keyframes: [.init(time: .zero, value: side, easing: out),
                                                          .init(time: .init(seconds: 1.1), value: Vec2(0, y), easing: .linear)])
        clip.opacity = .init(0, keyframes: [.init(time: .zero, value: 0, easing: .linear), .init(time: .init(seconds: 0.5), value: 1, easing: .linear)])
        return clip
    }
}
