import AVFoundation
import EditorCore
import RenderEngine
import SwiftUI
import UIKit

/// Anteprima con manipolazione diretta: un dito sposta, due dita scalano e ruotano
/// il livello selezionato. Se il livello è animato, ogni gesto scrive un keyframe.
struct PreviewCanvas: View {
    let session: EditorSession
    @State private var move = CGSize.zero
    @State private var zoom = 1.0
    @State private var turn = 0.0
    @State private var snap = Snap()

    private struct Snap: Equatable { var x = false, y = false, angle = false }

    private var canEdit: Bool {
        guard let clip = session.selectedClip, clip.span.contains(session.engine.currentTime),
              let path = session.project.path(of: clip.id) else { return false }
        return clip.content != .adjustment && session.project.tracks[path.track].kind != .audio
    }

    var body: some View {
        let canvas = session.project.canvas
        PlayerView(player: session.engine.player)
            .aspectRatio(CGFloat(canvas.width) / CGFloat(canvas.height), contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    ZStack {
                        if canEdit {
                            Rectangle().strokeBorder(Color.yellow.opacity(0.6), lineWidth: 1)
                            if snap.x { Rectangle().fill(Color.yellow).frame(width: 1) }
                            if snap.y { Rectangle().fill(Color.yellow).frame(height: 1) }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(gestures(in: geometry.size))
                    .onTapGesture { session.engine.togglePlayback() }
                }
            }
            .sensoryFeedback(.selection, trigger: snap)
            .accessibilityLabel("Anteprima del montaggio")
            .accessibilityAddTraits(.isButton)
    }

    private func gestures(in size: CGSize) -> some Gesture {
        SimultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { move = $0.translation; update(size) }
                .onEnded { _ in finish() },
            SimultaneousGesture(
                MagnifyGesture()
                    .onChanged { zoom = Double($0.magnification); update(size) }
                    .onEnded { _ in finish() },
                RotateGesture()
                    .onChanged { turn = $0.rotation.radians; update(size) }
                    .onEnded { _ in finish() }))
    }

    private func update(_ size: CGSize) {
        guard canEdit, size.width > 0, size.height > 0 else { return }
        if !session.isInteracting { session.beginInteraction() }
        let dx = Double(move.width / size.width), dy = Double(move.height / size.height)
        let (zoom, turn) = (zoom, turn)
        var hit = Snap()
        // La modifica riparte sempre dallo stato all'inizio del gesto, quindi si applica lo spostamento totale.
        if let clip = session.baseClip {
            let local = session.localTime, p = clip.transform.position.value(at: local)
            hit.x = dx != 0 && abs(p.x + dx) < 0.012
            hit.y = dy != 0 && abs(p.y + dy) < 0.012
            hit.angle = turn != 0 && Self.snapAngle(clip.transform.rotation.value(at: local) + turn).isSnapped
        }
        session.dragClip { clip, local in
            if dx != 0 || dy != 0 {
                let p = clip.transform.position.value(at: local)
                clip.transform.position.set(Vec2(hit.x ? 0 : p.x + dx, hit.y ? 0 : p.y + dy), at: local)
            }
            if zoom != 1 {
                clip.transform.scale.set(min(max(clip.transform.scale.value(at: local) * zoom, 0.05), 12), at: local)
            }
            if turn != 0 {
                clip.transform.rotation.set(Self.snapAngle(clip.transform.rotation.value(at: local) + turn).angle, at: local)
            }
        }
        if snap != hit { snap = hit }
    }

    /// Aggancio ai multipli di 90 gradi entro circa 3 gradi.
    private static func snapAngle(_ angle: Double) -> (angle: Double, isSnapped: Bool) {
        let quarter = (angle / (.pi / 2)).rounded() * .pi / 2
        return abs(angle - quarter) < 0.05 ? (quarter, true) : (angle, false)
    }

    private func finish() {
        move = .zero
        zoom = 1
        turn = 0
        snap = Snap()
        if session.isInteracting { session.endInteraction() }
    }
}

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
