import EditorCore
import RenderEngine
import SwiftUI
import UIKit

/// Timeline interattiva: cursore fisso al centro, contenuto che scorre sotto.
///
/// - un dito: scrubbing · due dita: zoom, ancorato al cursore
/// - tocco: seleziona · maniglie: trim · pressione lunga: sposta
///
/// (Il nome `TimelineView` appartiene già a SwiftUI.)
/// SwiftUI disegna; UIScrollView dà inerzia e gesture senza conflitti; tutta la
/// geometria sta in `TimelineLayout`.
public struct EditorTimelineView: View {
    let session: EditorSession
    public init(session: EditorSession) { self.session = session }

    public var body: some View {
        VStack(spacing: 0) {
            TimelineRuler(session: session)
                .frame(height: 24)
            TimelineScroller(
                session: session,
                // Letti qui: SwiftUI chiama `updateUIView` quando cambiano.
                contentSize: CGSize(width: session.layout.x(session.project.duration),
                                    height: session.layout.contentHeight(session.project)),
                playheadX: session.layout.x(session.engine.currentTime))
        }
        .overlay {
            Capsule()
                .fill(.white)
                .frame(width: 2)
                .shadow(radius: 2)
                .allowsHitTesting(false)
        }
        .background(Color.black)
        .onChange(of: session.engine.currentTime) { session.refreshWindow() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timeline")
        // VoiceOver: scorrere in su o in giù sposta il cursore di un fotogramma.
        .accessibilityAdjustableAction { direction in
            let frame = session.project.canvas.frameRate.frameDuration
            let now = session.engine.currentTime
            switch direction {
            case .increment: session.engine.seek(to: now + frame, exact: true)
            case .decrement: session.engine.seek(to: now - frame, exact: true)
            @unknown default: break
            }
        }
    }
}

// MARK: - Righello

private struct TimelineRuler: View {
    let session: EditorSession

    var body: some View {
        let layout = session.layout
        let now = session.engine.currentTime.seconds
        // Disegna solo le tacche visibili: il costo non dipende dalla durata del progetto.
        SwiftUI.Canvas { context, size in
            let step = layout.rulerStep()
            let half = Double(size.width) / 2 / layout.pointsPerSecond
            let first = max(0, Int(((now - half) / step).rounded(.down)))
            let last = max(first, Int(((now + half) / step).rounded(.up)))
            for i in first...last {
                let seconds = Double(i) * step
                let x = Double(size.width) / 2 + (seconds - now) * layout.pointsPerSecond
                context.draw(Text(Self.label(seconds, step: step))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.gray), at: CGPoint(x: x, y: Double(size.height) / 2))
            }
        }
        .accessibilityHidden(true)
    }

    static func label(_ seconds: Double, step: Double) -> String {
        let whole = Int(seconds + 0.0001)
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        return step >= 1 ? base : base + String(format: ".%d", Int((seconds * 10).rounded()) % 10)
    }
}

// MARK: - Clip

private struct TimelineContent: View {
    let session: EditorSession

    var body: some View {
        let project = session.project
        let layout = session.layout
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(project.tracks.enumerated()), id: \.element.id) { index, track in
                // Solo le clip vicine allo schermo diventano viste.
                ForEach(track.clips.filter { $0.span.overlaps(session.window) }) { clip in
                    let frame = layout.frame(of: clip, trackIndex: index, in: project)
                    ClipView(clip: clip, kind: track.kind, title: title(clip, project),
                             isSelected: session.selection == clip.id)
                        .frame(width: max(frame.width - 1, 2), height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .zIndex(session.selection == clip.id ? 1 : 0)
                }
            }
        }
        .allowsHitTesting(false)        // i tocchi li interpreta il coordinator
    }

    private func title(_ clip: Clip, _ project: Project) -> String {
        switch clip.content {
        case .media(let m): return project.media[m.assetID]?.name ?? "File mancante"
        case .text(let t): return t.string
        case .sticker(let name): return name
        case .adjustment: return "Regolazione"
        }
    }
}

private struct ClipView: View {
    let clip: Clip
    let kind: Track.Kind
    let title: String
    let isSelected: Bool

    private var color: Color {
        switch kind {
        case .main: return .blue
        case .overlay: return .indigo
        case .text: return .orange
        case .sticker: return .pink
        case .adjustment: return .purple
        case .audio: return .green
        }
    }

    var body: some View {
        // Qui andranno miniature e forma d'onda, generate in background e messe in cache.
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(0.45))
            .overlay(alignment: .leading) {
                HStack(spacing: 4) {
                    if clip.transitionIn != nil { Image(systemName: "square.on.square.intersection.dashed") }
                    if !clip.speed.isNormal { Image(systemName: "speedometer") }
                    Text(title).lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 8)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? Color.yellow : Color.white.opacity(0.15), lineWidth: isSelected ? 2 : 1)
            }
            .overlay(alignment: .leading) { if isSelected { handle.offset(x: -12) } }
            .overlay(alignment: .trailing) { if isSelected { handle.offset(x: 12) } }
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.yellow)
            .frame(width: 12)
            .overlay { Capsule().fill(Color.black.opacity(0.6)).frame(width: 2, height: 16) }
    }
}

// MARK: - Ponte UIKit

private struct TimelineScroller: UIViewRepresentable {
    let session: EditorSession
    let contentSize: CGSize
    let playheadX: Double

    func makeCoordinator() -> TimelineCoordinator { TimelineCoordinator(session: session) }

    func makeUIView(context: Context) -> TimelineScrollView {
        let view = TimelineScrollView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: TimelineScrollView, context: Context) {
        context.coordinator.sync(contentSize: contentSize, playheadX: playheadX)
    }
}

final class TimelineScrollView: UIScrollView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

@MainActor
final class TimelineCoordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let session: EditorSession
    private weak var scrollView: TimelineScrollView?
    private var host: UIHostingController<TimelineContent>?

    private let trimPan = UIPanGestureRecognizer()
    private let pinch = UIPinchGestureRecognizer()
    private let press = UILongPressGestureRecognizer()
    private let tap = UITapGestureRecognizer()

    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .medium)

    /// Tutto ciò che serve a una trascinata, fissato all'inizio della gesture.
    private struct Drag {
        var hit: TimelineLayout.Hit
        var startX: Double
        var clip: Clip
        var targets: [MediaTime]
        var snapped = false
    }
    private var drag: Drag?
    private var pinchBase = 80.0
    private var lastWidth: CGFloat = 0
    private var playheadX = 0.0
    private var isSyncing = false

    init(session: EditorSession) { self.session = session }

    func attach(to view: TimelineScrollView) {
        scrollView = view
        view.delegate = self
        view.showsHorizontalScrollIndicator = false
        view.showsVerticalScrollIndicator = false
        view.isDirectionalLockEnabled = true
        view.alwaysBounceHorizontal = true
        view.contentInsetAdjustmentBehavior = .never
        view.decelerationRate = .fast
        view.panGestureRecognizer.maximumNumberOfTouches = 1      // due dita = zoom

        let host = UIHostingController(rootView: TimelineContent(session: session))
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        view.addSubview(host.view)
        self.host = host

        trimPan.addTarget(self, action: #selector(handleTrim))
        pinch.addTarget(self, action: #selector(handlePinch))
        press.addTarget(self, action: #selector(handlePress))
        tap.addTarget(self, action: #selector(handleTap))
        press.minimumPressDuration = 0.3
        for recognizer in [trimPan, pinch, press, tap] as [UIGestureRecognizer] {
            recognizer.delegate = self
            view.addGestureRecognizer(recognizer)
        }
        // Se il dito parte da una maniglia vince il trim, altrimenti lo scorrimento.
        view.panGestureRecognizer.require(toFail: trimPan)

        view.onLayout = { [weak self] in self?.layoutChanged() }
    }

    // MARK: Sincronizzazione contenuto <-> cursore

    private func layoutChanged() {
        guard let scrollView, scrollView.bounds.width != lastWidth else { return }
        lastWidth = scrollView.bounds.width
        // Mezzo schermo di margine: inizio e fine possono raggiungere il cursore centrale.
        scrollView.contentInset = UIEdgeInsets(top: 0, left: lastWidth / 2, bottom: 0, right: lastWidth / 2)
        let width = Double(lastWidth)
        // Fuori dal ciclo di layout: qui SwiftUI non accetta modifiche allo stato.
        Task { @MainActor [session] in session.setViewportWidth(width) }
        applyOffset()
    }

    func sync(contentSize: CGSize, playheadX: Double) {
        guard let scrollView else { return }
        self.playheadX = playheadX
        isSyncing = true
        if scrollView.contentSize != contentSize {
            scrollView.contentSize = contentSize
            host?.view.frame = CGRect(origin: .zero, size: contentSize)
        }
        isSyncing = false
        // Se il dito (o l'inerzia) sta guidando, il cursore segue lo scorrimento e non viceversa.
        if !isUserScrolling { applyOffset() }
    }

    private var isUserScrolling: Bool {
        guard let s = scrollView else { return false }
        return s.isTracking || s.isDragging || s.isDecelerating
    }

    private func applyOffset() {
        guard let scrollView, lastWidth > 0 else { return }
        isSyncing = true
        scrollView.contentOffset.x = CGFloat(playheadX) - lastWidth / 2
        isSyncing = false
    }

    // MARK: Scrubbing

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { session.engine.pause() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isSyncing, isUserScrolling, drag == nil else { return }
        session.engine.seek(to: centerTime(scrollView), exact: false)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
        if !willDecelerate { settle(scrollView) }
    }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle(scrollView) }

    /// A dito fermo: fotogramma esatto.
    private func settle(_ scrollView: UIScrollView) {
        session.engine.seek(to: centerTime(scrollView).rounded(to: session.project.canvas.frameRate), exact: true)
    }

    private func centerTime(_ scrollView: UIScrollView) -> MediaTime {
        session.layout.time(atX: Double(scrollView.contentOffset.x + scrollView.bounds.width / 2))
    }

    // MARK: Zoom

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchBase = session.layout.pointsPerSecond
        case .changed:
            // `sync` rimette il cursore al centro: l'istante sotto il cursore non si muove.
            let before = session.layout.pointsPerSecond
            session.setZoom(pinchBase * Double(g.scale))
            let after = session.layout.pointsPerSecond
            let limits = TimelineLayout.zoomRange
            if after != before, after == limits.lowerBound || after == limits.upperBound {
                impactHaptic.impactOccurred()
            }
        default:
            break
        }
    }

    // MARK: Selezione, trim, spostamento

    private func hit(_ g: UIGestureRecognizer) -> TimelineLayout.Hit {
        session.layout.hitTest(g.location(in: host?.view), in: session.project, selection: session.selection)
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        switch hit(g) {
        case .clip(let id):
            session.select(session.selection == id ? nil : id)
            selectionHaptic.selectionChanged()
        case .empty:
            session.select(nil)
        case .trimStart, .trimEnd:
            break
        }
    }

    @objc private func handleTrim(_ g: UIPanGestureRecognizer) { handleDrag(g) }

    @objc private func handlePress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, case .clip(let id) = hit(g) {
            session.select(id)
            impactHaptic.impactOccurred()
        }
        handleDrag(g)
    }

    private func handleDrag(_ g: UIGestureRecognizer) {
        // Coordinate della vista, non del contenuto: il contenuto si sposta durante il trim.
        let x = Double(g.location(in: scrollView?.superview).x)
        switch g.state {
        case .began:
            // Il pan si riconosce dopo qualche punto: si riparte da dove il dito ha toccato.
            var target = trimTarget ?? hit(g)
            if g === press, let id = session.selection { target = .clip(id) }
            trimTarget = nil
            guard let clip = Self.clipID(target).flatMap(session.project.clip) else { return }
            let excluded = Set(session.project.tracks.flatMap(\.clips)
                .filter { $0.id == clip.id || (clip.linkID != nil && $0.linkID == clip.linkID) }.map(\.id))
            drag = Drag(hit: target, startX: x, clip: clip, targets: session.layout.snapTargets(
                in: session.project, excluding: excluded, playhead: session.engine.currentTime))
            selectionHaptic.prepare()
            session.beginInteraction()
        case .changed:
            guard var d = drag else { return }
            var delta = session.layout.time(atX: x - d.startX).rounded(to: session.project.canvas.frameRate)
            let edges: [MediaTime] = switch d.hit {
            case .trimStart: [d.clip.start + delta]
            case .trimEnd: [d.clip.span.end + delta]
            default: [d.clip.start + delta, d.clip.span.end + delta]
            }
            let snap = session.layout.snapDelta(edges: edges, targets: d.targets)
            if let snap { delta += snap }
            if (snap != nil) != d.snapped {
                d.snapped = snap != nil
                if d.snapped { selectionHaptic.selectionChanged() }     // un colpetto all'aggancio
            }
            drag = d
            session.updateInteraction { project in
                switch d.hit {
                case .trimStart(let id): try project.trimStart(id, by: delta)
                case .trimEnd(let id): try project.trimEnd(id, by: delta)
                case .clip(let id): try project.move(id, to: d.clip.start + delta)
                case .empty: break
                }
            }
        case .ended:
            drag = nil
            session.endInteraction()
        case .cancelled, .failed:
            drag = nil
            session.endInteraction(cancelled: true)
        default:
            break
        }
    }

    private var trimTarget: TimelineLayout.Hit?

    private static func clipID(_ hit: TimelineLayout.Hit) -> Clip.ID? {
        switch hit {
        case .clip(let id), .trimStart(let id), .trimEnd(let id): return id
        case .empty: return nil
        }
    }

    // MARK: Arbitraggio

    /// La maniglia si decide sul primo tocco, prima che il dito si sia spostato.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === trimPan else { return true }
        let target = session.layout.hitTest(touch.location(in: host?.view), in: session.project,
                                            selection: session.selection)
        switch target {
        case .trimStart, .trimEnd:
            trimTarget = target
            return true
        default:
            return false        // il pan non parte: scorrimento immediato, senza attese
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === press {
            if case .clip = hit(g) { return true }
            return false
        }
        return true
    }
}
