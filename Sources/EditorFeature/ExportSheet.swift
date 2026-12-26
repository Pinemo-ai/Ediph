import EditorCore
import RenderEngine
import SwiftUI

struct ExportSheet: View {
    private enum Phase: Equatable {
        case setup, running(Double), done(URL, saved: Bool), failed(String)
    }

    let session: EditorSession
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings()
    @State private var phase = Phase.setup
    @State private var task: Task<Void, Never>?
    @State private var movesFile = false
    @State private var copy: URL?
    @State private var note = ""
    @State private var preset: String?

    var body: some View {
        NavigationStack {
            ScrollView { VStack(spacing: 20) {
                switch phase {
                case .setup: setup
                case .running(let value): running(value)
                case .done(let url, let saved): done(url, saved)
                case .failed(let reason): failed(reason)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .top) }
            .fileMover(isPresented: $movesFile, file: copy) { result in
                if case .success = result { note = "File salvato" }
            }
            .navigationTitle("Esporta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Chiudi") { task?.cancel(); dismiss() }
                }
            }
        }
        .interactiveDismissDisabled(task != nil)
        .onAppear { settings.frameRate = session.project.canvas.frameRate }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            group("Pronto per") {
                ChoiceRow(options: Self.presets.map { ($0.title, $0.title) }, selection: preset) { title in
                    guard let chosen = Self.presets.first(where: { $0.title == title }) else { return }
                    settings = chosen.settings
                    settings.frameRate = session.project.canvas.frameRate
                    preset = title
                }
                if let hint { Text(hint).font(.footnote).foregroundStyle(Color.orange) }
            }
            group("Risoluzione") {
                ChoiceRow(options: [("720p", .hd720), ("1080p", .hd1080), ("4K", .uhd4K)], selection: settings.resolution) { settings.resolution = $0 }
            }
            group("Fotogrammi al secondo") {
                ChoiceRow(options: [("24", FrameRate.fps24), ("30", .fps30), ("60", .fps60)], selection: settings.frameRate) { settings.frameRate = $0 }
            }
            group("Formato") {
                ChoiceRow(options: [("HEVC, file più piccolo", .hevc), ("H.264, più compatibile", .h264), ("ProRes, per rilavorarlo", .proRes)], selection: settings.codec) { settings.codec = $0 }
            }
            DisclosureGroup("Opzioni avanzate") { advanced }
            let canvas = session.project.canvas
            let bytes = settings.estimatedBytes(duration: session.project.duration.seconds, aspect: Double(canvas.width) / Double(canvas.height))
            Text("Dimensione stimata: \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                .font(.footnote).foregroundStyle(Color.gray)
            Button { start() } label: {
                Text(settings.audioOnly ? "Esporta l'audio" : "Esporta e salva in Foto").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var advanced: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Esporta solo l'audio", isOn: $settings.audioOnly).frame(minHeight: 44)
            if !settings.audioOnly, settings.codec != .proRes {
                group("Bitrate video (Mbit/s)") {
                    ChoiceRow(options: [("Automatico", nil), ("5", 5), ("10", 10), ("20", 20), ("40", 40), ("80", 80)] as [(title: String, value: Double?)],
                              selection: .some(settings.videoMbps)) { settings.videoMbps = $0 }
                }
            }
            group("Codifica audio") {
                ChoiceRow(options: [("AAC", .aac), ("Apple Lossless", .lossless), ("Non compresso", .pcm)], selection: settings.audioCodec) { settings.audioCodec = $0 }
            }
            if settings.audioCodec == .aac {
                group("Bitrate audio (kbit/s)") {
                    ChoiceRow(options: [96, 128, 192, 256, 320].map { ("\($0)", $0) }, selection: settings.audioKbps) { settings.audioKbps = $0 }
                }
            }
            group("Campionamento") {
                ChoiceRow(options: [("44,1 kHz", 44_100), ("48 kHz", 48_000)], selection: settings.sampleRate) { settings.sampleRate = $0 }
            }
        }
        .padding(.top, 8)
    }

    private func running(_ value: Double) -> some View {
        VStack(spacing: 16) {
            ProgressView(value: value) { Text("Esportazione in corso") } currentValueLabel: { Text("\(Int(value * 100))%") }
            Text("Tieni l'app aperta: iOS ferma l'esportazione in background.")
                .font(.footnote).foregroundStyle(Color.gray)
            Button("Annulla", role: .cancel) { task?.cancel() }.frame(minHeight: 44)
        }
    }

    private func done(_ url: URL, _ saved: Bool) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Color.green)
            Text(settings.audioOnly ? "Audio pronto" : saved ? "Video salvato in Foto" : "Video pronto, ma non salvato in Foto: consenti l'accesso in Impostazioni")
                .multilineTextAlignment(.center)
            ShareLink("Condividi", item: url).frame(minHeight: 44)
            Button("Salva in File o su un cloud", systemImage: "folder") { saveCopy(of: url) }.frame(minHeight: 44)
            if url.pathExtension == "mp4" {
                Button("Aggiungi alla mia pagina", systemImage: "person.crop.square") { addToPage(url) }.frame(minHeight: 44)
            } else if !settings.audioOnly {
                Text("Per la pagina personale esporta in H.264: non tutti i browser leggono gli altri formati.").font(.caption2).foregroundStyle(Color.gray)
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Color.gray) }
            Button("Nuova esportazione") { phase = .setup }.frame(minHeight: 44)
        }
    }

    private struct Preset {
        var title: String
        /// Verticale, orizzontale, o indifferente.
        var isTall: Bool?
        var settings: ExportSettings
        init(_ title: String, isTall: Bool?, _ resolution: ExportSettings.Resolution, _ codec: ExportSettings.Codec, mbps: Double?) {
            self.title = title
            self.isTall = isTall
            settings = ExportSettings()
            settings.resolution = resolution
            settings.codec = codec
            settings.videoMbps = mbps
        }
    }

    /// Valori larghi: le piattaforme ricomprimono sempre, quindi conviene dare più qualità del necessario.
    private static let presets: [Preset] = [
        .init("TikTok, Reels, Shorts", isTall: true, .hd1080, .h264, mbps: 15), .init("YouTube", isTall: false, .hd1080, .h264, mbps: 15),
        .init("YouTube 4K", isTall: false, .uhd4K, .hevc, mbps: 45), .init("Messaggi", isTall: nil, .hd720, .h264, mbps: 3),
        .init("Pagina personale", isTall: nil, .hd1080, .h264, mbps: 8), .init("Archivio", isTall: nil, .hd1080, .proRes, mbps: nil),
    ]

    private var hint: String? {
        guard let isTall = Self.presets.first(where: { $0.title == preset })?.isTall else { return nil }
        let canvas = session.project.canvas
        if isTall, canvas.height <= canvas.width { return "Il montaggio non è verticale: puoi cambiarlo dal pannello Formato." }
        if !isTall, canvas.width <= canvas.height { return "Il montaggio non è orizzontale: puoi cambiarlo dal pannello Formato." }
        return nil
    }

    private func addToPage(_ url: URL) {
        note = "Aggiunta in corso…"
        Task {
            do {
                try await PortfolioImporter.add(url, title: session.project.name, to: session.store.portfolio)
                note = "Aggiunto alla tua pagina"
            } catch { note = "Non aggiunto: \(error.localizedDescription)" }
        }
    }

    /// Si sposta una copia: l'originale resta disponibile per la condivisione.
    private func saveCopy(of url: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            copy = target
            movesFile = true
        } catch { note = "Copia non riuscita: \(error.localizedDescription)" }
    }

    private func failed(_ reason: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 44)).foregroundStyle(Color.orange)
            Text(reason).multilineTextAlignment(.center)
            Button("Riprova") { phase = .setup }.frame(minHeight: 44)
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(Color.gray)
            content()
        }
    }

    private func start() {
        session.engine.pause()
        phase = .running(0)
        let project = session.project, settings = settings
        let name = project.name.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name.isEmpty ? "Video" : name)
            .appendingPathExtension(settings.fileExtension)
        let exporter = ProjectExporter(mediaRoot: session.store.folder(project.id))
        UIApplication.shared.isIdleTimerDisabled = true         // lo schermo non si spegne a metà
        task = Task {
            defer {
                task = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                try await exporter.export(project, settings: settings, to: url) { value in
                    Task { @MainActor in if case .running = phase { phase = .running(value) } }
                }
                var saved = false
                if !settings.audioOnly { saved = (try? await PhotoLibrary.save(video: url)) != nil }
                phase = .done(url, saved: saved)
            } catch {
                phase = Task.isCancelled || error is CancellationError
                    ? .setup : .failed("Esportazione non riuscita: \(error.localizedDescription)")
            }
        }
    }
}
