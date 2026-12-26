import EditorCore
import RenderEngine
import SwiftUI

/// Toglie le pause, ma prima dice quante sono e quanto si accorcia il video.
struct PauseSection: View {
    let session: EditorSession
    @State private var minimum = 0.6

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pause del parlato").font(.caption2).foregroundStyle(Color.gray)
            if session.pauses.isEmpty {
                ChoiceRow(options: [("Oltre 0,3 s", 0.3), ("0,6 s", 0.6), ("1 s", 1), ("2 s", 2)], selection: minimum) { minimum = $0 }
                Button("Cerca le pause", systemImage: "waveform.slash") { session.findPauses(longerThan: minimum) }
                    .font(.footnote).frame(minHeight: 44).disabled(session.job != nil)
            } else {
                let saved = session.pauses.reduce(0) { $0 + $1.duration.seconds }
                Text("\(session.pauses.count) pause, \(String(format: "%.1f", saved)) secondi in meno. Testi e livelli restano al loro posto, la musica non si interrompe.")
                    .font(.footnote)
                HStack {
                    Button("Togli tutte") { session.removePauses() }.buttonStyle(.borderedProminent)
                    Button("Lascia stare") { session.forgetPauses() }
                }
                .font(.footnote).frame(minHeight: 44)
            }
        }
        .onDisappear { session.forgetPauses() }
    }
}

/// Testo letto da una voce sintetica.
struct SpeakSection: View {
    let session: EditorSession
    @State private var voices: [SpeechMaker.Voice] = []
    @State private var voice: String?
    @State private var rate = 1.0
    @State private var pitch = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Leggi ad alta voce").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: voices.map { ($0.name + ($0.isHighQuality ? " ★" : ""), $0.id) }, selection: voice) { voice = $0 }
            ChoiceRow(options: [("Lenta", 0.85), ("Normale", 1.0), ("Veloce", 1.15)], selection: rate) { rate = $0 }
            ChoiceRow(options: [("Tono grave", 0.8), ("Normale", 1.0), ("Acuto", 1.25)], selection: pitch) { pitch = $0 }
            Button("Crea la voce", systemImage: "speaker.wave.3") { session.speakSelection(voice: voice, rate: rate, pitch: pitch) }
                .font(.footnote).frame(minHeight: 44).disabled(session.job != nil)
            Text("Le voci con ★ sono le più naturali. Altre si scaricano da Impostazioni, Accessibilità, Contenuto letto ad alta voce.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
        .onAppear {
            voices = SpeechMaker.voices(language: Locale.current.language.languageCode?.identifier ?? "it")
            voice = voices.first?.id
        }
    }
}

/// Corregge una parola ovunque e, volendo, la ricorda per i prossimi video.
struct CorrectionSection: View {
    let session: EditorSession
    @State private var wrong = ""
    @State private var right = ""
    @State private var remembers = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Correggi una parola in tutti i sottotitoli").font(.caption2).foregroundStyle(Color.gray)
            HStack {
                TextField("Sbagliata", text: $wrong).textFieldStyle(.roundedBorder)
                TextField("Giusta", text: $right).textFieldStyle(.roundedBorder)
                Button("Correggi") {
                    session.correctSubtitles(wrong, to: right, remember: remembers)
                    wrong = ""
                    right = ""
                }
                .disabled(wrong.isEmpty || right.isEmpty)
            }
            .font(.footnote)
            Toggle("Ricordala per i prossimi video", isOn: $remembers).font(.footnote).frame(minHeight: 40)
        }
    }
}

struct SteadyPanel: View {
    let session: EditorSession

    var body: some View {
        let steady = session.selectedClip?.media?.steady
        PanelFrame(session: session, title: "Stabilizza") {
            ChoiceRow(options: [("Spenta", nil), ("Leggera", .light), ("Media", .medium), ("Treppiede", .tripod)] as [(title: String, value: Stabilization.Strength?)],
                      selection: .some(steady?.strength)) { session.stabilize($0) }
                .disabled(session.job != nil)
            if let steady {
                Text("Mosso ridotto del \(Int(steady.gain * 100))%, immagine ingrandita del \(Int(((steady.zoom - 1) * 100).rounded()))% per nascondere i bordi.")
                    .font(.footnote)
            }
            Text("L'analisi si fa una volta sola: poi puoi cambiare intensità, tagliare e cambiare velocità senza ripeterla.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
    }
}

/// Dai video lunghi ai momenti che reggono da soli.
struct HighlightsPanel: View {
    let session: EditorSession
    @State private var length = 1

    private static let lengths: [(title: String, range: ClosedRange<Double>)] = [("15-30 s", 15...30), ("20-60 s", 20...60), ("60-90 s", 60...90)]

    var body: some View {
        PanelFrame(session: session, title: "Clip brevi") {
            ChoiceRow(options: Self.lengths.enumerated().map { ($0.element.title, $0.offset) }, selection: length) { length = $0 }
            Button("Trova i momenti migliori", systemImage: "wand.and.stars") {
                session.findHighlights(locale: Locale.current, length: Self.lengths[length].range)
            }
            .frame(minHeight: 44)
            .disabled(session.job != nil)
            ForEach(session.highlights, id: \.span) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    Text(Self.describe(item)).font(.caption).foregroundStyle(Color.gray)
                    HStack {
                        Button("Guarda", systemImage: "play") { session.showHighlight(item) }
                        Spacer()
                        Button("Crea la clip", systemImage: "plus.rectangle.portrait") { session.createShort(item) }.disabled(session.job != nil)
                    }
                    .font(.footnote).frame(minHeight: 44)
                }
                .padding(10)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
            Text("Ogni clip comincia e finisce con una frase intera e diventa un progetto verticale a parte. Il parlato viene analizzato sull'iPhone.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
    }

    private static func describe(_ item: Highlight) -> String {
        let a = Int(item.span.start.seconds), d = Int(item.span.duration.seconds.rounded())
        return ([String(format: "da %d:%02d, %d secondi", a / 60, a % 60, d)] + item.reasons).joined(separator: " · ")
    }
}
