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

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                switch phase {
                case .setup: setup
                case .running(let value): running(value)
                case .done(let url, let saved): done(url, saved)
                case .failed(let reason): failed(reason)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
            group("Risoluzione") {
                ChoiceRow(options: [("720p", .hd720), ("1080p", .hd1080), ("4K", .uhd4K)], selection: settings.resolution) { settings.resolution = $0 }
            }
            group("Fotogrammi al secondo") {
                ChoiceRow(options: [("24", FrameRate.fps24), ("30", .fps30), ("60", .fps60)], selection: settings.frameRate) { settings.frameRate = $0 }
            }
            group("Formato") {
                ChoiceRow(options: [("HEVC, file più piccolo", .hevc), ("H.264, più compatibile", .h264)], selection: settings.codec) { settings.codec = $0 }
            }
            let canvas = session.project.canvas
            let bytes = settings.estimatedBytes(duration: session.project.duration.seconds, aspect: Double(canvas.width) / Double(canvas.height))
            Text("Dimensione stimata: \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))")
                .font(.footnote).foregroundStyle(Color.gray)
            Button { start() } label: {
                Text("Esporta e salva in Foto").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
        }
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
            Text(saved ? "Video salvato in Foto" : "Video pronto, ma non salvato in Foto: consenti l'accesso in Impostazioni")
                .multilineTextAlignment(.center)
            ShareLink("Condividi", item: url).frame(minHeight: 44)
            Button("Nuova esportazione") { phase = .setup }.frame(minHeight: 44)
        }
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
            .appendingPathExtension(settings.codec == .hevc ? "mov" : "mp4")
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
                let saved = (try? await PhotoLibrary.save(video: url)) != nil
                phase = .done(url, saved: saved)
            } catch {
                phase = Task.isCancelled || error is CancellationError
                    ? .setup : .failed("Esportazione non riuscita: \(error.localizedDescription)")
            }
        }
    }
}
