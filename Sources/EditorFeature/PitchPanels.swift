import EditorCore
import RenderEngine
import SwiftUI

/// Intonatore dal vivo e lettura delle note di una clip.
struct PitchPanel: View {
    let session: EditorSession
    @State private var live = LivePitch()
    @State private var isolates = true
    @State private var naming = PitchOverlay.Naming.italian

    var body: some View {
        PanelFrame(session: session, title: "Intonazione") {
            if session.selectedClip?.media != nil {
                Text("Scrive nel video la nota cantata in questa clip, istante per istante.").font(.footnote)
                Toggle("Isola prima la voce (se c'è musica)", isOn: Binding(get: { isolates }, set: { isolates = $0 }))
                    .font(.footnote).frame(minHeight: 44)
                Button("Mostra la nota nel video", systemImage: "music.quarternote.3") { session.addPitchOverlay(isolatingVoice: isolates) }
                    .frame(minHeight: 44)
                    .disabled(session.job != nil)
            }
            Text("Prova dal vivo").font(.caption2).foregroundStyle(Color.gray)
            meter
            ChoiceRow(options: [("Do Re Mi", .italian), ("C D E", .english)], selection: naming) { naming = $0 }
            Button(live.isListening ? "Ferma" : "Ascolta il microfono", systemImage: live.isListening ? "stop.circle" : "mic") { toggle() }
                .frame(minHeight: 44)
                .disabled(session.recorder.isRecording)
        }
        .onDisappear { live.stop() }
    }

    private var meter: some View {
        let reading = live.pitch.map(PitchOverlay.reading)
        let cents = reading?.cents ?? 0
        return VStack(spacing: 6) {
            Text(reading.map { PitchOverlay.name(of: $0.note, naming: naming, showsOctave: true) } ?? "–")
                .font(.system(size: 44, weight: .bold))
                .foregroundStyle(reading == nil ? Color.gray : abs(cents) <= 12 ? Color.green : abs(cents) <= 28 ? Color.yellow : Color.red)
            GeometryReader { geometry in
                ZStack {
                    Capsule().fill(Color.white.opacity(0.25)).frame(height: 6)
                    Rectangle().fill(Color.white).frame(width: 2, height: 18)
                    Circle().fill(reading == nil ? Color.gray : Color.yellow).frame(width: 16, height: 16)
                        .offset(x: CGFloat(cents / 50) * (geometry.size.width / 2 - 8))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 22)
            Text(reading == nil ? "In attesa della voce" : String(format: "%+.0f centesimi", cents)).font(.caption2).foregroundStyle(Color.gray)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.map { "Nota \(PitchOverlay.name(of: $0.note, naming: naming, showsOctave: true))" } ?? "Nessuna nota")
    }

    private func toggle() {
        if live.isListening { live.stop(); return }
        session.engine.pause()
        Task {
            do { try await live.start() } catch { session.message = "Microfono non disponibile: consenti l'accesso in Impostazioni" }
        }
    }
}

/// Opzioni del livello con la nota: sostituiscono il campo di testo nel pannello Testo.
struct PitchOptions: View {
    let session: EditorSession
    let overlay: PitchOverlay

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let accuracy = overlay.accuracy() {
                Text("Intonato per il \(Int((accuracy * 100).rounded()))% del tempo cantato (entro un quarto di semitono)").font(.footnote)
            }
            ChoiceRow(options: [("Do Re Mi", .italian), ("C D E", .english)], selection: overlay.naming) { new in change { $0.naming = new } }
            ChoiceRow(options: [("Diesis ♯", false), ("Bemolle ♭", true)], selection: overlay.usesFlats) { new in change { $0.usesFlats = new } }
            option("Numero dell'ottava", \.showsOctave)
            option("Barra dell'intonazione", \.showsGauge)
            option("Traccia della melodia", \.showsCurve)
            HStack {
                Text("Trasposizione: \(overlay.transpose) semitoni").font(.footnote)
                Spacer()
                Button("Giù", systemImage: "minus") { change { $0.transpose = max(-24, $0.transpose - 1) } }
                Button("Su", systemImage: "plus") { change { $0.transpose = min(24, $0.transpose + 1) } }
            }
            .labelStyle(.iconOnly)
            .frame(minHeight: 44)
            ParameterSlider(session: session, title: "La (Hz)", value: overlay.tuning, range: 415...466, fallback: 440, format: { String(format: "%.0f", $0) }) { new in
                session.dragClip { clip, _ in Self.edit(&clip) { $0.tuning = new.rounded() } }
            }
        }
    }

    private func option(_ title: String, _ key: WritableKeyPath<PitchOverlay, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { overlay[keyPath: key] }, set: { on in change { $0[keyPath: key] = on } }))
            .font(.footnote)
            .frame(minHeight: 40)
    }

    private func change(_ edit: @escaping (inout PitchOverlay) -> Void) { session.editClip { Self.edit(&$0, edit) } }

    private static func edit(_ clip: inout Clip, _ edit: (inout PitchOverlay) -> Void) {
        guard case .text(var text) = clip.content, var overlay = text.pitch else { return }
        edit(&overlay)
        text.pitch = overlay
        clip.content = .text(text)
    }
}

/// Versioni salvate del montaggio.
struct VersionsSheet: View {
    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var versions: [ProjectStore.Version] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Il lavoro si salva da solo a ogni modifica e riparte da dove l'hai lasciato. Una versione serve per provare strade diverse e poter tornare indietro.")
                        .font(.footnote).foregroundStyle(Color.gray)
                    HStack {
                        TextField("Nome della versione", text: $name).textFieldStyle(.roundedBorder)
                        Button("Salva") {
                            let title = name.isEmpty ? "Versione \(versions.count + 1)" : name
                            name = ""
                            Task { await session.saveVersion(title); await reload() }
                        }
                        .frame(minHeight: 44)
                    }
                    ForEach(versions) { version in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(version.name).font(.headline)
                                Text(version.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(Color.gray)
                            }
                            Spacer()
                            Button("Riprendi") { Task { await session.restore(version); dismiss() } }.frame(minHeight: 44)
                            Button("Elimina", systemImage: "trash", role: .destructive) {
                                Task { try? await session.store.deleteVersion(version.id, of: session.project.id); await reload() }
                            }
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Versioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } } }
        }
        .task { await reload() }
    }

    private func reload() async { versions = await session.store.versions(of: session.project.id) }
}
