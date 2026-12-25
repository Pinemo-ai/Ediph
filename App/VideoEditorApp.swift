import AVFoundation
import EditorCore
import EditorFeature
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Da copiare nel target app (vedi README).

@main
struct VideoEditorApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var session: EditorSession?
    @State private var failure: String?
    private let store = ProjectStore(root: URL.documentsDirectory.appending(path: "Projects"))
    @AppStorage("lastProject") private var lastProject = ""

    var body: some Scene {
        WindowGroup {
            Group {
                if let session {
                    EditorScreen(session: session) { ImportButton(session: $0) }
                } else if let failure {
                    ContentUnavailableView("Progetto non apribile", systemImage: "exclamationmark.triangle",
                                           description: Text(failure))
                } else {
                    ProgressView()
                }
            }
            .task { await open() }
        }
        .onChange(of: phase) {
            // iOS può terminare l'app in background senza preavviso.
            if phase == .background { Task { await store.flushAll() } }
        }
    }

    private func open() async {
        guard session == nil else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        do {
            let project: Project
            if ProcessInfo.processInfo.arguments.contains("-demo") {
                // Usato dai test: un montaggio pronto, senza passare da Foto.
                project = try await DemoProject.make(in: store)
            } else if let id = UUID(uuidString: lastProject),
               FileManager.default.fileExists(atPath: store.folder(id).path) {
                project = try await store.load(id)
            } else {
                project = Project(name: "Nuovo progetto")
                try await store.save(project)
                lastProject = project.id.uuidString
            }
            session = EditorSession(project: project, store: store)
        } catch {
            failure = "Il file del progetto non si legge: \(error.localizedDescription)"
        }
    }
}

/// PhotosPicker non richiede il permesso di accesso all'intera libreria.
private struct ImportButton: View {
    let session: EditorSession
    @State private var items: [PhotosPickerItem] = []
    @State private var isImporting = false

    var body: some View {
        PhotosPicker(selection: $items, matching: .videos, preferredItemEncoding: .current) {
            if isImporting { ProgressView() } else { Label("Aggiungi video", systemImage: "plus") }
        }
        .disabled(isImporting)
        .onChange(of: items) {
            guard !items.isEmpty else { return }
            let selected = items
            items = []
            isImporting = true
            Task {
                for item in selected { await add(item) }
                isImporting = false
            }
        }
    }

    private func add(_ item: PhotosPickerItem) async {
        do {
            guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else { return }
            let folder = session.store.mediaFolder(session.project.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let id = UUID()
            let name = "\(id.uuidString).\(movie.url.pathExtension)"
            let destination = folder.appending(path: name)
            try FileManager.default.moveItem(at: movie.url, to: destination)

            let asset = AVURLAsset(url: destination)
            // La traccia video, non il file: l'audio dura spesso qualche millisecondo in più.
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                session.message = "Il file non contiene video"
                return
            }
            let range = try await video.load(.timeRange)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            session.append(MediaAsset(id: id, kind: .video, name: "Video", relativePath: "media/\(name)",
                                      duration: MediaTime(seconds: range.duration.seconds), hasAudio: !audio.isEmpty))
        } catch {
            session.message = "Importazione non riuscita: \(error.localizedDescription)"
        }
    }
}

/// Riceve il video come file: caricarlo in memoria con `Data` farebbe chiudere l'app sui 4K lunghi.
private struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = FileManager.default.temporaryDirectory
                .appending(path: UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return ImportedMovie(url: copy)
        }
    }
}
