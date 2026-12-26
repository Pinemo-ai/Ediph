import EditorCore
import RenderEngine
import SwiftUI

/// Tutte le tracce in un elenco: silenzio, visibilità, blocco e ordine dei livelli.
struct TracksPanel: View {
    let session: EditorSession

    var body: some View {
        let project = session.project
        PanelFrame(session: session, title: "Tracce") {
            ForEach(session.layout.displayOrder(project).map { project.tracks[$0] }) { track in
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.name(track.kind)).font(.footnote)
                        Text(track.clips.count == 1 ? "1 clip" : "\(track.clips.count) clip")
                            .font(.caption2).foregroundStyle(Color.gray)
                    }
                    Spacer()
                    if track.kind != .main, track.kind != .audio {
                        icon("Porta sopra", "chevron.up", isOn: false) { session.perform { try $0.moveTrack(track.id, up: true) } }
                            .disabled(!canMove(track, up: true))
                        icon("Porta sotto", "chevron.down", isOn: false) { session.perform { try $0.moveTrack(track.id, up: false) } }
                            .disabled(!canMove(track, up: false))
                    }
                    if track.kind == .main || track.kind == .overlay || track.kind == .audio {
                        icon(track.isMuted ? "Riattiva l'audio" : "Silenzia", track.isMuted ? "speaker.slash.fill" : "speaker.wave.2",
                             isOn: track.isMuted) { toggle(track.id, \.isMuted) }
                    }
                    if track.kind != .audio {
                        icon(track.isHidden ? "Mostra" : "Nascondi", track.isHidden ? "eye.slash.fill" : "eye",
                             isOn: track.isHidden) { toggle(track.id, \.isHidden) }
                    }
                    icon(track.isLocked ? "Sblocca" : "Blocca", track.isLocked ? "lock.fill" : "lock.open",
                         isOn: track.isLocked) { toggle(track.id, \.isLocked) }
                }
                .frame(minHeight: 48)
            }
        }
    }

    private func canMove(_ track: Track, up: Bool) -> Bool {
        var copy = session.project
        return (try? copy.moveTrack(track.id, up: up)) != nil
    }

    private func toggle(_ id: Track.ID, _ key: WritableKeyPath<Track, Bool>) {
        session.perform { try $0.updateTrack(id) { $0[keyPath: key].toggle() } }
    }

    private func icon(_ title: String, _ name: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(title, systemImage: name, action: action)
            .labelStyle(.iconOnly)
            .foregroundStyle(isOn ? Color.yellow : Color.white)
            .frame(width: 44, height: 44)
    }

    static func name(_ kind: Track.Kind) -> String {
        switch kind {
        case .main: "Principale"
        case .overlay: "Sovrapposizione"
        case .text: "Testo"
        case .sticker: "Sticker"
        case .adjustment: "Regolazione"
        case .audio: "Audio"
        }
    }
}

/// Trattamenti della voce, dentro il pannello Audio.
struct VoiceSection: View {
    let session: EditorSession
    static let names: [(title: String, value: VoiceEffect?)] = [
        ("Originale", nil), ("Pulita", .clean), ("Telefono", .telephone), ("Sala", .hall),
        ("Acuta", .high), ("Profonda", .deep), ("Robot", .robot),
    ]

    var body: some View {
        let current = session.selectedClip?.media.flatMap { session.project.media[$0.assetID]?.voiceEffect }
        VStack(alignment: .leading, spacing: 4) {
            Text("Voce").font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: Self.names.map { ($0.title, $0.value) }, selection: .some(current)) { session.setVoiceEffect($0) }
                .disabled(session.job != nil)
            Text("Pulita toglie rumori e musica di sottofondo.").font(.caption2).foregroundStyle(Color.gray)
        }
    }
}

/// Taglio a tempo, visibile quando la musica selezionata ha i battiti.
struct BeatCutSection: View {
    let session: EditorSession
    let music: Clip.ID
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(count) battiti trovati: le clip si agganciano a questi punti. Monta a tempo, con uno stacco ogni:")
                .font(.caption2).foregroundStyle(Color.gray)
            ChoiceRow(options: [("1 battito", 1), ("2 battiti", 2), ("4 battiti", 4), ("8 battiti", 8)], selection: nil) { every in
                session.perform { try $0.cutToBeats(of: music, every: every) }
            }
        }
    }
}

/// Rallentatore con fotogrammi generati, dentro il pannello Velocità.
struct SmoothMotionSection: View {
    let session: EditorSession
    let clip: Clip

    var body: some View {
        let isSlow = clip.speed.points.contains { $0.speed < 1 }
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Movimento fluido", isOn: Binding(get: { clip.media?.smooth != nil }, set: { session.setSmoothMotion($0) }))
                .frame(minHeight: 44)
                .disabled(!SlowMotion.isSupported || session.job != nil || (!isSlow && clip.media?.smooth == nil))
            Text(SlowMotion.isSupported
                ? "Genera i fotogrammi mancanti nei tratti rallentati. Se cambi la velocità va riattivato."
                : "Questo iPhone non può generare fotogrammi: il rallentatore ripete quelli esistenti.")
                .font(.caption2).foregroundStyle(Color.gray)
        }
    }
}
