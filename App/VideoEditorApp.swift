import AVFoundation
import EditorCore
import EditorFeature
import SwiftUI

@main
struct VideoEditorApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var demo: Project?
    @State private var isReady = false
    private let store = ProjectStore(root: URL.documentsDirectory.appending(path: "Projects"))

    var body: some Scene {
        WindowGroup {
            Group {
                if isReady {
                    ProjectLibraryView(store: store, initial: demo)
                } else {
                    ProgressView()
                }
            }
            .task {
                guard !isReady else { return }
                ProStore.shared.start()
                // `.playback`: l'audio si sente anche con il tasto silenzioso inserito.
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                if ProcessInfo.processInfo.arguments.contains("-demo") {
                    // Usato dalle prove: un montaggio pronto, senza passare da Foto.
                    demo = try? await DemoProject.make(in: store)
                }
                isReady = true
            }
        }
        .onChange(of: phase) {
            // iOS può terminare l'app in background senza preavviso.
            if phase == .background { Task { await store.flushAll() } }
            // Un rinnovo, una scadenza o un rimborso possono arrivare mentre l'app non era in primo piano.
            if phase == .active { Task { await ProStore.shared.refresh() } }
        }
    }
}
