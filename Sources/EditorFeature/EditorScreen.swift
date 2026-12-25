import AVFoundation
import EditorCore
import RenderEngine
import SwiftUI
import UIKit

/// Schermata completa: anteprima, trasporto, timeline, strumenti contestuali.
public struct EditorScreen<Importer: View>: View {
    @State private var session: EditorSession
    @State private var showsColor = false
    private let importer: (EditorSession) -> Importer

    public init(session: EditorSession, @ViewBuilder importer: @escaping (EditorSession) -> Importer) {
        _session = State(initialValue: session)
        self.importer = importer
    }

    public var body: some View {
        VStack(spacing: 0) {
            PlayerView(player: session.engine.player)
                .overlay { status }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            transport
            EditorTimelineView(session: session)
                .frame(height: 260)
            toolbar
        }
        .background(Color.black)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showsColor) {
            ColorPanel(session: session)
                .presentationDetents([.height(260)])
                // L'anteprima resta visibile e utilizzabile mentre si regola.
                .presentationBackgroundInteraction(.enabled)
        }
        .alert("Avviso", isPresented: Binding(get: { session.message != nil },
                                              set: { if !$0 { session.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(session.message ?? "")
        }
    }

    @ViewBuilder private var status: some View {
        switch session.engine.state {
        case .empty: Text("Aggiungi un video per iniziare").foregroundStyle(Color.gray)
        case .building: ProgressView()
        case .failed(let reason): Text(reason).multilineTextAlignment(.center).padding().foregroundStyle(Color.red)
        case .ready: EmptyView()
        }
    }

    private var transport: some View {
        HStack(spacing: 20) {
            Text(timecode(session.engine.currentTime))
                .font(.system(.footnote, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("timecode")
            Button("Riproduci o metti in pausa", systemImage: session.engine.isPlaying ? "pause.fill" : "play.fill") {
                session.engine.togglePlayback()
            }
            .accessibilityValue(session.engine.isPlaying ? "in riproduzione" : "in pausa")
            HStack(spacing: 20) {
                Button("Annulla", systemImage: "arrow.uturn.backward") { session.undo() }
                    .disabled(!session.canUndo)
                Button("Ripristina", systemImage: "arrow.uturn.forward") { session.redo() }
                    .disabled(!session.canRedo)
                importer(session)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal)
        .frame(height: 44)
    }

    /// Una sola riga, che cambia in base alla selezione.
    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                Button("Dividi", systemImage: "scissors") { session.splitAtPlayhead() }
                if session.selection != nil {
                    Button("Elimina", systemImage: "trash") { session.deleteSelection() }
                    Button("Colore", systemImage: "camera.filters") { showsColor = true }
                    Menu {
                        Button("0,5x") { session.setSpeed(.constant(0.5)) }
                        Button("1x") { session.setSpeed(.normal) }
                        Button("2x") { session.setSpeed(.constant(2)) }
                        Button("Rampa eroe") {
                            session.setSpeed(SpeedCurve(points: [.init(0, 2), .init(0.45, 0.4), .init(0.6, 0.4), .init(1, 2)]))
                        }
                    } label: { Label("Velocità", systemImage: "speedometer") }
                    Menu {
                        Button("Nessuna") { session.setTransition(nil) }
                        Button("Dissolvenza") { session.setTransition(.dissolve) }
                        Button("Zoom") { session.setTransition(.zoomBlur) }
                        Button("Glitch") { session.setTransition(.glitch) }
                        Button("Scorrimento") { session.setTransition(.slide) }
                    } label: { Label("Transizione", systemImage: "square.on.square.intersection.dashed") }
                    Button("Separa audio", systemImage: "waveform") { session.detachAudio() }
                }
            }
            .labelStyle(ToolLabelStyle())
            .padding(.horizontal)
        }
        .frame(height: 64)
    }

    private func timecode(_ time: MediaTime) -> String {
        let fps = session.project.canvas.frameRate.framesPerSecond
        let whole = Int(time.seconds + 1e-6)
        let frame = Int((time.seconds - Double(whole)) * fps + 1e-3)
        return String(format: "%02d:%02d:%02d", whole / 60, whole % 60, max(0, frame))
    }
}

private struct ToolLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon.font(.title3)
            configuration.title.font(.caption2)
        }
        .frame(minWidth: 52, minHeight: 48)
    }
}

private struct ColorPanel: View {
    let session: EditorSession
    private let controls: [(String, String, ClosedRange<Double>, Double)] = [
        ("Esposizione", "exposure", -2...2, 0), ("Contrasto", "contrast", 0.5...1.5, 1),
        ("Saturazione", "saturation", 0...2, 1), ("Temperatura", "temperature", -1...1, 0),
    ]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(controls, id: \.1) { name, key, range, fallback in
                HStack {
                    Text(name).font(.footnote).frame(width: 100, alignment: .leading)
                    Slider(value: Binding(get: { value(key, fallback) }, set: { session.setGrade(key, $0) }),
                           in: range) { editing in
                        if editing { session.beginInteraction() } else { session.endInteraction() }
                    }
                }
            }
        }
        .padding()
        .disabled(session.selection == nil)
    }

    private func value(_ key: String, _ fallback: Double) -> Double {
        guard let clip = session.selectedClip,
              let parameter = clip.effects.first(where: { $0.kind == .colorGrade })?.parameters[key]
        else { return fallback }
        return parameter.value(at: session.engine.currentTime - clip.start)
    }
}

// MARK: - Player

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ view: PlayerLayerView, context: Context) {}
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
