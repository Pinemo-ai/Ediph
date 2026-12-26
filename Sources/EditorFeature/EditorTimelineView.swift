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
                    ClipView(session: session, clip: clip, kind: track.kind,
                             width: frame.width, height: frame.height, originX: frame.minX,
                             isSelected: session.selection == clip.id)
                        .frame(width: max(frame.width - 1, 2), height: frame.height)
                        .opacity(track.isHidden || (track.kind == .audio && track.isMuted) ? 0.4 : 1)
                        .offset(x: frame.minX, y: frame.minY)
                        .zIndex(session.selection == clip.id ? 1 : 0)
                }
            }
            if let main = project.tracks.firstIndex(where: \.isMagnetic) {
                let y = layout.rowY(trackIndex: main, in: project) + layout.mainHeight / 2
                let shown = layout.x(session.window.start)...layout.x(session.window.end)
                ForEach(layout.junctions(in: project).filter { shown.contains($0.x) }, id: \.id) { j in
                    JunctionBadge(hasTransition: j.hasTransition, isSelected: session.junction == j.id)
                        .offset(x: j.x - 11, y: y - 11)
                        .zIndex(2)
                }
            }
        }
        .allowsHitTesting(false)        // i tocchi li interpreta il coordinator
    }
}

private struct JunctionBadge: View {
    let hasTransition: Bool
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(isSelected ? Color.yellow : Color.white)
            .frame(width: 22, height: 22)
            .overlay {
                Image(systemName: hasTransition ? "arrow.left.arrow.right" : "plus")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.black)
            }
    }
}

private struct ClipView: View {
    let session: EditorSession
    let clip: Clip
    let kind: Track.Kind
    let width: Double
    let height: Double
    let originX: Double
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

    private var asset: MediaAsset? { clip.media.flatMap { session.project.media[$0.assetID] } }

    private var title: String {
        switch clip.content {
        case .media: return asset?.name ?? "File mancante"
        case .text(let t): return t.string
        case .sticker(let name): return name
        case .adjustment: return "Regolazione"
        }
    }

    /// Parte della clip vicina allo schermo, in punti dal suo inizio. Miniature e forma d'onda
    /// si disegnano solo lì: una clip molto ingrandita può essere larga migliaia di punti.
    private var visible: ClosedRange<Double> {
        let a = session.layout.x(session.window.start) - originX, b = session.layout.x(session.window.end) - originX
        let low = min(max(a, 0), width)
        return low...max(low, min(b, width))
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(color.opacity(0.5))
            .overlay(alignment: .topLeading) {
                if let asset, let url = session.url(of: clip) {
                    if kind == .audio {
                        WaveformView(session: session, clip: clip, url: url, visible: visible, height: height)
                            .offset(x: visible.lowerBound)
                    } else {
                        ThumbnailStrip(session: session, clip: clip, url: url, isVideo: asset.kind == .video,
                                       visible: visible, height: height)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topLeading) { label }
            .overlay(alignment: .bottomLeading) { keyframes }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? Color.yellow : Color.white.opacity(0.15), lineWidth: isSelected ? 2 : 1)
            }
            .overlay(alignment: .leading) { if isSelected { handle.offset(x: -12) } }
            .overlay(alignment: .trailing) { if isSelected { handle.offset(x: 12) } }
    }

    private var label: some View {
        HStack(spacing: 4) {
            if !clip.speed.isNormal {
                Image(systemName: "speedometer")
                Text(String(format: "%.1fx", clip.speed.average))
            }
            if clip.effect(.removeBackground) != nil { Image(systemName: "person.crop.rectangle") }
            if clip.cubeRecipe != nil || clip.effect(.colorGrade) != nil { Image(systemName: "camera.filters") }
            Text(title).lineLimit(1)
        }
        .font(.caption2)
        .foregroundStyle(Color.white)
        .padding(.horizontal, 5)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
        .padding(3)
        .offset(x: visible.lowerBound)          // il nome resta leggibile anche a metà clip
    }

    private var keyframes: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(clip.keyframeTimes.filter { visible.contains(session.layout.x($0)) }, id: \.self) { time in
                Image(systemName: "diamond.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Color.yellow)
                    .offset(x: session.layout.x(time) - 5, y: -3)
            }
        }
    }

    private var handle: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.yellow)
            .frame(width: 12)
            .overlay { Capsule().fill(Color.black.opacity(0.6)).frame(width: 2, height: 16) }
    }
}

private struct ThumbnailStrip: View {
    let session: EditorSession
    let clip: Clip
    let url: URL
    let isVideo: Bool
    let visible: ClosedRange<Double>
    let height: Double

    var body: some View {
        let tile = height * 0.7
        let first = Int(visible.lowerBound / tile), last = max(first, Int(visible.upperBound / tile))
        ZStack(alignment: .topLeading) {
            ForEach(Array(first...last), id: \.self) { i in
                ThumbnailTile(store: session.thumbnails, url: url, isVideo: isVideo,
                              seconds: sourceSeconds(at: (Double(i) + 0.5) * tile), step: step(tile))
                    .frame(width: tile, height: height)
                    .clipped()
                    .offset(x: Double(i) * tile)
            }
        }
    }

    private func sourceSeconds(at x: Double) -> Double {
        let local = session.layout.time(atX: x).clamped(.zero, clip.duration)
        return clip.sourceTime(atLocal: local)?.seconds ?? 0
    }

    /// Intervallo a potenze di due: ingrandendo poco alla volta le miniature già pronte restano valide.
    private func step(_ tile: Double) -> Double {
        let seconds = tile / session.layout.pointsPerSecond * clip.speed.average
        return pow(2, log2(max(seconds, 0.125)).rounded(.down))
    }
}

private struct ThumbnailTile: View {
    let store: ThumbnailStore
    let url: URL
    let isVideo: Bool
    let seconds: Double
    let step: Double
    @State private var image: CGImage?

    private struct Request: Hashable { var url: URL; var bucket: Int; var step: Double }

    var body: some View {
        ZStack {
            Color.white.opacity(0.05)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }
        }
        .task(id: Request(url: url, bucket: Int(seconds / step), step: step)) {
            // Chi scorre veloce non chiede miniature che non vedrà.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            if let new = await store.image(for: url, isVideo: isVideo, at: seconds, step: step), !Task.isCancelled { image = new }
        }
    }
}

private struct WaveformView: View {
    let session: EditorSession
    let clip: Clip
    let url: URL
    let visible: ClosedRange<Double>
    let height: Double
    @State private var levels: AudioLevels?

    var body: some View {
        let layout = session.layout
        SwiftUI.Canvas { context, size in
            guard let levels else { return }
            let bar = 3.0
            var path = Path()
            var x = (visible.lowerBound / bar).rounded(.down) * bar
            while x < visible.upperBound {
                let a = clip.sourceTime(atLocal: layout.time(atX: max(x, 0)))?.seconds ?? 0
                let b = clip.sourceTime(atLocal: layout.time(atX: x + bar).clamped(.zero, clip.duration))?.seconds ?? a
                let gain = clip.volume.value(at: layout.time(atX: x))
                // Radice quadrata: i passaggi piano restano visibili.
                let level = min(1, Double(levels.peak(from: a, to: b).squareRoot()) * gain)
                let h = max(1, level * (size.height - 6))
                path.addRect(CGRect(x: x - visible.lowerBound, y: (size.height - h) / 2, width: bar - 1, height: h))
                x += bar
            }
            context.fill(path, with: .color(.green))
        }
        .frame(width: max(visible.upperBound - visible.lowerBound, 1), height: height)
        .task(id: url) { levels = await session.audio.levels(for: url) }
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

    /// La pressione lunga su una giunzione afferra la clip che le sta sotto.
    private func pressTarget(_ g: UIGestureRecognizer) -> Clip.ID? {
        switch hit(g) {
        case .clip(let id), .junction(let id): return id
        default: return nil
        }
    }

    private func hit(_ g: UIGestureRecognizer) -> TimelineLayout.Hit {
        session.layout.hitTest(g.location(in: host?.view), in: session.project, selection: session.selection)
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        switch hit(g) {
        case .clip(let id):
            session.select(session.selection == id ? nil : id)
            selectionHaptic.selectionChanged()
        case .junction(let id):
            session.openTransition(id)
            selectionHaptic.selectionChanged()
        case .empty:
            session.select(nil)
        case .trimStart, .trimEnd:
            break
        }
    }

    @objc private func handleTrim(_ g: UIPanGestureRecognizer) { handleDrag(g) }

    @objc private func handlePress(_ g: UILongPressGestureRecognizer) {
        if g.state == .began, let id = pressTarget(g) {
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
                case .junction, .empty: break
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
        case .junction, .empty: return nil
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
            switch hit(g) {
            case .clip, .junction: return pressTarget(g) != nil
            default: return false
            }
        }
        return true
    }
}
