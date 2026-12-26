import EditorCore
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

/// Schermata di montaggio: anteprima, trasporto, timeline e una sola area per strumenti e pannelli.
public struct EditorScreen: View {
    @State private var session: EditorSession
    @State private var exports = false
    @State private var picksAudio = false
    @State private var showsVersions = false
    private let onClose: () -> Void

    public init(session: EditorSession, onClose: @escaping () -> Void) {
        _session = State(initialValue: session)
        self.onClose = onClose
    }

    /// Alta quanto le tracce presenti: lo spazio che avanza va all'anteprima.
    private var timelineHeight: CGFloat {
        let content = 24 + session.layout.contentHeight(session.project) + 8
        return min(max(content, 110), session.tool == nil ? 270 : 130)
    }

    public var body: some View {
        VStack(spacing: 0) {
            topBar
            PreviewCanvas(session: session)
                .overlay { status }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 4)
            transport
            EditorTimelineView(session: session)
                .frame(height: timelineHeight)
            if let tool = session.tool {
                panel(tool).frame(height: 300)
            } else {
                toolbar
            }
        }
        .animation(.snappy(duration: 0.25), value: session.tool)
        .background(Color.black)
        .preferredColorScheme(.dark)
        .overlay(alignment: .top) { jobBanner }
        .sheet(isPresented: $exports) { ExportSheet(session: session) }
        .sheet(isPresented: $showsVersions) { VersionsSheet(session: session) }
        .fileImporter(isPresented: $picksAudio, allowedContentTypes: [.audio]) { result in
            guard let url = try? result.get() else { return }
            session.run("Importazione") { try await MediaImporter.addAudio(url, to: session) }
        }
        .alert("Avviso", isPresented: Binding(get: { session.message != nil },
                                              set: { if !$0 { session.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(session.message ?? "")
        }
    }

    // MARK: Barre

    private var topBar: some View {
        HStack {
            Button("Progetti", systemImage: "chevron.left") {
                Task { await session.suspend(); onClose() }
            }
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            Spacer()
            Text(session.project.name).font(.subheadline).lineLimit(1)
            Spacer()
            Button("Versioni", systemImage: "clock.arrow.circlepath") { showsVersions = true }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
            Button("Esporta") { exports = true }
                .buttonStyle(.borderedProminent)
                .disabled(session.project.duration == .zero || session.job != nil)
        }
        .padding(.horizontal, 12)
    }

    private var jobBanner: some View {
        Group {
            if let job = session.job {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(job).font(.footnote)
                    Button("Annulla") { session.cancelJob() }.font(.footnote)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 52)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch session.engine.state {
        case .empty: Text("Tocca Media per aggiungere un video o una foto").font(.footnote).foregroundStyle(Color.gray)
        case .building: ProgressView()
        case .failed(let reason): Text(reason).font(.footnote).multilineTextAlignment(.center).padding().foregroundStyle(Color.red)
        case .ready: EmptyView()
        }
    }

    private var transport: some View {
        HStack(spacing: 18) {
            Text(timecode(session.engine.currentTime))
                .font(.system(.footnote, design: .monospaced))
                .accessibilityIdentifier("timecode")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Riproduci o metti in pausa", systemImage: session.engine.isPlaying ? "pause.fill" : "play.fill") {
                session.engine.togglePlayback()
            }
            .accessibilityValue(session.engine.isPlaying ? "in riproduzione" : "in pausa")
            HStack(spacing: 18) {
                Button("Keyframe", systemImage: session.isOnKeyframe ? "diamond.fill" : "diamond") { session.toggleKeyframe() }
                    .disabled(session.selection == nil)
                Button("Annulla", systemImage: "arrow.uturn.backward") { session.undo() }
                    .disabled(!session.canUndo)
                Button("Ripristina", systemImage: "arrow.uturn.forward") { session.redo() }
                    .disabled(!session.canRedo)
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
            HStack(spacing: 16) {
                Button("Dividi", systemImage: "scissors") { session.splitAtPlayhead() }
                if let clip = session.selectedClip {
                    clipTools(clip)
                } else {
                    projectTools
                }
            }
            .labelStyle(ToolLabelStyle())
            .foregroundStyle(Color.white)
            .padding(.horizontal)
        }
        .frame(height: 64)
    }

    @ViewBuilder private var projectTools: some View {
        ImportButton(session: session)
        Button("Testo", systemImage: "textformat") { session.addText() }
        open(.subtitles, "captions.bubble")
        Button("Musica", systemImage: "music.note") { picksAudio = true }
        Button(session.recorder.isRecording ? "Ferma" : "Voce",
               systemImage: session.recorder.isRecording ? "stop.circle.fill" : "mic") { session.toggleVoiceover() }
            .tint(session.recorder.isRecording ? Color.red : Color.white)
        open(.stickers, "face.smiling")
        Button("Regolazione", systemImage: "slider.horizontal.3") { session.addAdjustment() }
        open(.pitch, "tuningfork")
        open(.highlights, "wand.and.stars")
        open(.script, "text.quote")
        if !session.project.templateSlots.isEmpty {
            ReplaceButton(session: session, title: "Usa come modello", icon: "rectangle.stack.badge.play", slots: session.project.templateSlots)
                .disabled(session.job != nil)
        }
        open(.format, "aspectratio")
        open(.tracks, "square.3.layers.3d")
    }

    @ViewBuilder private func clipTools(_ clip: Clip) -> some View {
        let isAudio = session.project.path(of: clip.id).map { session.project.tracks[$0.track].kind == .audio } ?? false
        Button("Elimina", systemImage: "trash") { session.deleteSelection() }
        if case .text = clip.content { open(.text, "textformat") }
        if clip.media != nil {
            open(.speed, "speedometer")
            if isAudio || hasAudio(clip) { open(.audio, "speaker.wave.2") }
            if isAudio { open(.karaoke, "music.mic") }
            if isAudio || hasAudio(clip) { open(.pitch, "tuningfork") }
        }
        if !isAudio {
            open(.color, "camera.filters")
            open(.effects, "sparkles")
            if clip.content != .adjustment { open(.mask, "person.crop.rectangle") }
            if isVideo(clip) {
                Button("Fermo", systemImage: "pause.rectangle") { session.freezeFrame() }
                    .disabled(session.job != nil || !isOnMain(clip))
                open(.steady, "gyroscope")
                open(.retouch, "face.smiling.inverse")
                Button("Centra soggetto", systemImage: "person.fill.viewfinder") { session.reframeSelection() }
                    .disabled(session.job != nil)
            }
            if clip.media == nil, clip.content != .adjustment {
                Button("Segui", systemImage: "scope") { session.followSubject() }
                    .disabled(session.job != nil)
            }
            if clip.transform != ClipTransform() {
                Button("Reimposta", systemImage: "arrow.counterclockwise") { session.editClip { $0.resetTransform() } }
            }
            if clip.media != nil {
                ReplaceButton(session: session, title: "Sostituisci", icon: "arrow.triangle.2.circlepath", slots: [clip.id])
                    .disabled(session.job != nil)
                Button("Sovrapponi", systemImage: "pip") { session.toggleOverlay() }
            }
        }
        Button("Duplica", systemImage: "plus.square.on.square") { session.duplicateSelection() }
    }

    private func isVideo(_ clip: Clip) -> Bool {
        clip.media.flatMap { session.project.media[$0.assetID]?.kind } == .video
    }

    private func isOnMain(_ clip: Clip) -> Bool {
        session.project.path(of: clip.id).map { session.project.tracks[$0.track].isMagnetic } ?? false
    }

    private func hasAudio(_ clip: Clip) -> Bool {
        clip.media.flatMap { session.project.media[$0.assetID]?.hasAudio } ?? false
    }

    private func open(_ tool: Tool, _ icon: String) -> some View {
        Button(tool.title, systemImage: icon) { session.tool = tool }
    }

    @ViewBuilder private func panel(_ tool: Tool) -> some View {
        switch tool {
        case .text: TextPanel(session: session)
        case .stickers: StickerPanel(session: session)
        case .audio: AudioPanel(session: session)
        case .speed: SpeedPanel(session: session)
        case .color: ColorPanel(session: session)
        case .effects: EffectsPanel(session: session)
        case .mask: MaskPanel(session: session)
        case .transition: TransitionPanel(session: session)
        case .subtitles: SubtitlePanel(session: session)
        case .format: FormatPanel(session: session)
        case .tracks: TracksPanel(session: session)
        case .karaoke: KaraokePanel(session: session)
        case .pitch: PitchPanel(session: session)
        case .steady: SteadyPanel(session: session)
        case .highlights: HighlightsPanel(session: session)
        case .retouch: RetouchPanel(session: session)
        case .script: ScriptPanel(session: session)
        }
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
            configuration.icon.font(.title3).frame(height: 24)
            configuration.title.font(.caption2)
        }
        .frame(minWidth: 56, minHeight: 48)
    }
}
