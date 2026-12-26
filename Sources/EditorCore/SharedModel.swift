import Foundation

/// Un montaggio senza le foto e i video di chi lo ha creato: tempi, scritte, colori, effetti e keyframe.
/// È un file che si manda a chiunque; chi lo riceve ci mette i propri contenuti. Non serve un server.
public struct SharedModel: Codable, Hashable, Sendable {
    public struct Slot: Codable, Hashable, Sendable {
        public var assetID: UUID
        public var kind: MediaAsset.Kind
        /// Proporzioni del contenuto originale: servono a ricalcolare i ritagli.
        public var aspect: Double
        /// Durata più lunga con cui compare.
        public var seconds: Double
    }
    public static let fileExtension = "ediph"
    public static let currentVersion = 1

    public var version = SharedModel.currentVersion
    public var name: String
    public var author: String?
    public var slots: [Slot]
    public var project: Project
    /// Base originale da ricalcolare: la musica di altri non viaggia mai con il modello.
    public var groove: SoundMaker.Groove?
    public var bpm: Double?

    public enum ShareError: Error { case empty, newerVersion, unreadable }

    /// `aspects`: larghezza/altezza dei contenuti, per identificativo.
    public init(_ source: Project, name: String, author: String? = nil, aspects: [UUID: Double]) throws {
        var p = source
        self.name = name
        self.author = author
        p.id = UUID()
        p.name = name
        p.playhead = nil
        // L'audio resta fuori: può essere musica altrui o la voce di chi monta.
        p.tracks.removeAll { $0.kind == .audio }
        var order: [UUID] = [], length: [UUID: Double] = [:]
        for t in p.tracks.indices {
            for c in p.tracks[t].clips.indices {
                guard var m = p.tracks[t].clips[c].media else { continue }
                m.smooth = nil; m.enhanced = nil; m.steady = nil; m.audioDetached = false
                p.tracks[t].clips[c].content = .media(m)
                // LUT importate e filtri da file non viaggiano: resterebbe un collegamento rotto.
                p.tracks[t].clips[c].effects.removeAll { $0.kind == .lut }
                if !order.contains(m.assetID) { order.append(m.assetID) }
                length[m.assetID] = max(length[m.assetID] ?? 0, p.tracks[t].clips[c].duration.seconds)
            }
        }
        // Gli sticker personali sono immagini di chi monta.
        slots = order.compactMap { id in
            source.media[id].map { Slot(assetID: id, kind: $0.kind, aspect: aspects[id] ?? 0.5625, seconds: length[id] ?? 0) }
        }
        guard !slots.isEmpty else { throw ShareError.empty }
        p.media = [:]
        for (i, slot) in slots.enumerated() {
            p.media[slot.assetID] = MediaAsset(id: slot.assetID, kind: slot.kind, name: "Contenuto \(i + 1)", relativePath: "", duration: slot.kind == .video ? .init(seconds: 3600) : .zero, hasAudio: false)
        }
        project = p
        if let id = source.modelID, let model = EditModel.named(id) { groove = model.groove; bpm = model.bpm }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Un file ricevuto da altri: si controlla prima di usarlo.
    public static func decode(_ data: Data) throws -> SharedModel {
        struct Header: Decodable { var version: Int }
        guard data.count < 20_000_000, let header = try? JSONDecoder().decode(Header.self, from: data) else { throw ShareError.unreadable }
        guard header.version <= currentVersion else { throw ShareError.newerVersion }
        guard let model = try? JSONDecoder().decode(SharedModel.self, from: data), !model.slots.isEmpty, model.slots.count <= 200 else { throw ShareError.unreadable }
        let clips = model.project.tracks.flatMap(\.clips)
        guard clips.count <= 2000, clips.allSatisfy({ $0.duration > .zero && $0.start >= .zero }), model.project.canvas.width > 0, model.project.canvas.height > 0,
              model.project.media.values.allSatisfy({ $0.relativePath.isEmpty }),
              clips.allSatisfy({ c in c.effects.allSatisfy { !($0.resource ?? "").contains("/") } }) else { throw ShareError.unreadable }
        return model
    }

    /// Mette i propri contenuti al posto degli originali, ovunque comparissero.
    public func filled(with items: [ModelMedia], name: String) throws -> Project {
        guard !items.isEmpty else { throw ShareError.empty }
        var p = project
        p.id = UUID()
        p.name = name
        for (i, slot) in slots.enumerated() {
            let item = items[i % items.count]
            for t in p.tracks.indices {
                for c in p.tracks[t].clips.indices where p.tracks[t].clips[c].media?.assetID == slot.assetID {
                    let id = p.tracks[t].clips[c].id
                    p.tracks[t].clips[c].refit(from: slot.aspect, to: item.aspect, canvas: Double(p.canvas.width) / Double(p.canvas.height))
                    let before = p.tracks[t].clips[c].duration
                    try p.replaceMedia(of: id, with: item.asset)
                    // Su una traccia libera la clip può solo accorciarsi.
                    if let path = p.path(of: id), p.tracks[path.track].clips[path.clip].duration > before { p.tracks[path.track].clips[path.clip].duration = before }
                }
            }
        }
        let used = Set(p.tracks.flatMap(\.clips).compactMap { $0.media?.assetID })
        p.media = p.media.filter { used.contains($0.key) }
        return p
    }
}

extension Clip {
    /// Il nuovo contenuto ha altre proporzioni: la parte visibile resta grande uguale e nello stesso posto.
    mutating func refit(from old: Double, to new: Double, canvas: Double) {
        guard old > 0, new > 0, abs(old - new) > 1e-6 else { return }
        func fitted(_ a: Double) -> Vec2 { let w = min(1, a / canvas); return Vec2(w, w / a * canvas) }     // in frazioni del canvas
        let a = fitted(old), b = fitted(new)
        let hasWindow = effect(.mask)?.parameters["shape"]?.base == 1
        let w: Double = hasWindow ? (effect(.mask)?.parameters["w"]?.base ?? 0.5) * 2 : 1
        let h: Double = hasWindow ? (effect(.mask)?.parameters["h"]?.base ?? 0.5) * 2 : 1
        // Chi copriva tutta l'area deve continuare a coprirla.
        let ratio: Double = hasWindow ? max(a.x * w / b.x, a.y * h / b.y) : Reframe.fillScale(source: new, canvas: canvas) / Reframe.fillScale(source: old, canvas: canvas)
        guard hasWindow || transform.scale.base * min(a.x, a.y) >= 0.999 else { return }
        transform.scale = .init(transform.scale.base * ratio, keyframes: transform.scale.keyframes.map { .init(time: $0.time, value: $0.value * ratio, easing: $0.easing) })
        if hasWindow {
            editEffect(.mask) { e in
                e.parameters["w"] = .init(a.x * w / (b.x * ratio) / 2)
                e.parameters["h"] = .init(a.y * h / (b.y * ratio) / 2)
            }
        }
    }
}

// MARK: - Forma breve, per i codici QR

extension SharedModel {
    /// Identificativi sostituiti da numeri: il testo si comprime molto meglio e non contiene nulla
    /// che riconduca al progetto di partenza.
    public func short() throws -> Data {
        var ids: [Substring: Int] = [:], out = "", text = Substring(String(decoding: try encoded(), as: UTF8.self))
        while let quote = text.firstIndex(of: "\"") {
            let start = text.index(after: quote)
            guard let end = text.index(start, offsetBy: 36, limitedBy: text.endIndex), end < text.endIndex, text[end] == "\"", UUID(uuidString: String(text[start..<end])) != nil else {
                out += text[..<start]
                text = text[start...]
                continue
            }
            let id = text[start..<end], n = ids[id] ?? ids.count
            ids[id] = n
            out += text[..<start] + "§\(n)§"
            text = text[end...]
        }
        return Data((out + text).utf8)
    }

    public static func decodeShort(_ data: Data) throws -> SharedModel {
        guard data.count < 20_000_000 else { throw ShareError.unreadable }
        var ids: [Int: String] = [:]
        let parts = String(decoding: data, as: UTF8.self).components(separatedBy: "\"§")
        guard var out = parts.first else { throw ShareError.unreadable }
        for part in parts.dropFirst() {
            guard let end = part.range(of: "§\""), let n = Int(part[..<end.lowerBound]) else { out += "\"§" + part; continue }
            let id = ids[n] ?? UUID().uuidString
            ids[n] = id
            out += "\"\(id)\"" + part[end.upperBound...]
        }
        return try decode(Data(out.utf8))
    }
}
