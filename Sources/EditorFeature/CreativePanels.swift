import EditorCore
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

/// Ritocco della pelle, volti da nascondere, aumento della risoluzione.
struct RetouchPanel: View {
    let session: EditorSession

    var body: some View {
        PanelFrame(session: session, title: "Migliora", onReset: { session.editClip { $0.removeEffect(.retouch) } }) {
            if let clip = session.selectedClip {
                let isOn = clip.effect(.retouch) != nil
                Toggle("Ritocco della pelle", isOn: Binding(get: { isOn }, set: { on in
                    session.editClip { clip in
                        if on { clip.editEffect(.retouch) { $0.parameters = ["smooth": .init(0.5), "light": .init(0.2), "warmth": .init(0)] } }
                        else { clip.removeEffect(.retouch) }
                    }
                }))
                .font(.footnote).frame(minHeight: 44)
                if isOn {
                    slider("Levigatura", "smooth", 0...1, 0.5)
                    slider("Luce", "light", 0...1, 0.2)
                    slider("Colorito", "warmth", -1...1, 0)
                    Text("Agisce solo sulla pelle e ne conserva la trama: occhi, labbra e capelli restano nitidi.")
                        .font(.caption2).foregroundStyle(Color.gray)
                }
                Text("Nascondi un volto").font(.caption2).foregroundStyle(Color.gray)
                HStack {
                    Button("Sfoca", systemImage: "drop.halffull") { session.coverFace(pixelated: false) }
                    Button("Pixel", systemImage: "square.grid.3x3.fill") { session.coverFace(pixelated: true) }
                }
                .font(.footnote).frame(minHeight: 44).disabled(session.job != nil)
                Text("Copre il volto più grande dal cursore in poi e lo segue. Controlla sempre il risultato prima di pubblicare.")
                    .font(.caption2).foregroundStyle(Color.gray)
                Toggle("Aumenta la risoluzione", isOn: Binding(get: { clip.media?.enhanced != nil }, set: { session.enhance($0) }))
                    .font(.footnote).frame(minHeight: 44)
                    .disabled(!Upscaler.isSupported || session.job != nil)
                Text(Upscaler.isSupported ? "Ricostruisce i dettagli di video vecchi o piccoli. Non si somma a Movimento fluido."
                     : "Questo iPhone non può aumentare la risoluzione.").font(.caption2).foregroundStyle(Color.gray)
            }
        }
    }

    private func slider(_ title: String, _ key: String, _ range: ClosedRange<Double>, _ fallback: Double) -> some View {
        ParameterSlider(session: session, title: title, value: session.parameter(.retouch, key, default: fallback), range: range, fallback: fallback) {
            session.setParameter(.retouch, key, $0)
        }
    }
}

/// Il montaggio come testo: si toccano le parole e si cancellano dal video.
struct ScriptPanel: View {
    let session: EditorSession
    @State private var chosen: Set<Int> = []

    var body: some View {
        PanelFrame(session: session, title: "Trascrizione") {
            if !session.isScriptCurrent {
                if !session.script.isEmpty {
                    Text("Il montaggio è cambiato: serve una nuova trascrizione.").font(.footnote)
                }
                Button("Trascrivi il montaggio", systemImage: "text.quote") {
                    chosen = []
                    session.transcribe(locale: Locale.current)
                }
                .frame(minHeight: 44)
                .disabled(session.job != nil)
                Text("Poi tocca le parole da togliere: spariscono anche dal video. Tutto avviene sull'iPhone.")
                    .font(.caption2).foregroundStyle(Color.gray)
            } else {
                HStack {
                    Button("Trova esitazioni") {
                        chosen = Script.hesitations(in: session.script)
                        if chosen.isEmpty { session.message = "Nessuna esitazione trovata" }
                    }
                    Spacer()
                    Button("Togli \(chosen.count)", role: .destructive) {
                        let words = chosen
                        chosen = []
                        session.deleteWords(words)
                    }
                    .disabled(chosen.isEmpty)
                }
                .font(.footnote).frame(minHeight: 44)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], alignment: .leading, spacing: 6) {
                    ForEach(Array(session.script.enumerated()), id: \.offset) { item in
                        word(item.element.text, item.offset)
                    }
                }
            }
        }
    }

    private func word(_ text: String, _ index: Int) -> some View {
        let isChosen = chosen.contains(index)
        return Button {
            if isChosen { chosen.remove(index) } else { chosen.insert(index) }
            session.engine.seek(to: session.script[index].span.start, exact: true)
        } label: {
            Text(text).font(.footnote).lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minHeight: 36)
                .background(isChosen ? Color.red.opacity(0.6) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isChosen ? "da togliere" : "")
    }
}

/// Sottotitoli da e verso altri programmi.
struct SubtitleFileSection: View {
    let session: EditorSession
    @State private var picks = false
    @State private var file: URL?

    var body: some View {
        HStack {
            Button("Importa .srt") { picks = true }
            Spacer()
            if let file { ShareLink("Condividi .srt", item: file) } else { Button("Esporta .srt") { export() } }
        }
        .font(.footnote)
        .frame(minHeight: 44)
        .fileImporter(isPresented: $picks, allowedContentTypes: [UTType(filenameExtension: "srt") ?? .plainText, .plainText]) { result in
            guard case .success(let url) = result else { return }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                session.message = "File non leggibile"
                return
            }
            session.importSubtitles(text)
        }
    }

    private func export() {
        let text = SubRip.text(of: session.project)
        guard !text.isEmpty else { session.message = "Non ci sono sottotitoli da esportare"; return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Sottotitoli.srt")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            file = url
        } catch { session.message = error.localizedDescription }
    }
}
