import EditorCore
import SwiftUI

/// Slider dei pannelli: un trascinamento è un solo passo di annullamento,
/// un doppio tocco sul nome riporta al valore iniziale.
struct ParameterSlider: View {
    let session: EditorSession
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let fallback: Double
    var format: (Double) -> String = { String(format: "%.2f", $0) }
    let onChange: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.footnote)
                .frame(width: 92, alignment: .leading)
                .onTapGesture(count: 2, perform: reset)
            Slider(value: Binding(get: { value }, set: { new in
                // VoiceOver cambia il valore senza inizio e fine: si apre e chiude qui.
                if session.isInteracting { onChange(new) } else { once(new) }
            }), in: range) { editing in
                if editing { session.beginInteraction() } else { session.endInteraction() }
            }
            .accessibilityLabel(title)
            Text(format(value))
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(value == fallback ? Color.gray : Color.yellow)
                .frame(width: 48, alignment: .trailing)
        }
        .frame(minHeight: 36)
    }

    private func reset() { once(fallback) }

    private func once(_ new: Double) {
        session.beginInteraction()
        onChange(new)
        session.endInteraction()
    }
}

/// Riga di scelte a pillola.
struct ChoiceRow<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    let selection: Value?
    let onSelect: (Value) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.value) { option in
                    Button(option.title) { onSelect(option.value) }
                        .font(.footnote)
                        .foregroundStyle(option.value == selection ? Color.black : Color.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(option.value == selection ? Color.yellow : Color.white.opacity(0.14), in: Capsule())
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

struct SwatchRow: View {
    let selection: RGBA
    var includesClear = false
    let onSelect: (RGBA) -> Void

    private static let palette: [RGBA] = [
        .white, .black, RGBA(1, 0.85, 0.1), RGBA(1, 0.45, 0.1), RGBA(0.95, 0.2, 0.25), RGBA(1, 0.4, 0.7),
        RGBA(0.6, 0.35, 0.95), RGBA(0.2, 0.5, 1), RGBA(0.2, 0.8, 0.85), RGBA(0.25, 0.8, 0.4),
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if includesClear {
                    Button { onSelect(.clear) } label: {
                        Image(systemName: "slash.circle").font(.title2)
                    }
                    .accessibilityLabel("Nessun colore")
                }
                ForEach(Self.palette, id: \.self) { color in
                    Button { onSelect(color) } label: {
                        Circle()
                            .fill(Color(red: color.r, green: color.g, blue: color.b))
                            .frame(width: 30, height: 30)
                            .overlay { Circle().strokeBorder(color == selection ? Color.yellow : Color.white.opacity(0.3), lineWidth: color == selection ? 3 : 1) }
                    }
                }
                ColorPicker("Altro colore", selection: Binding(get: {
                    Color(red: selection.r, green: selection.g, blue: selection.b)
                }, set: { new in
                    let c = new.resolve(in: EnvironmentValues())
                    onSelect(RGBA(Double(c.red), Double(c.green), Double(c.blue)))
                }), supportsOpacity: false)
                .labelsHidden()
            }
            .frame(minHeight: 40)
        }
    }
}

/// Ruota colore. Il cursore si muove a un terzo della velocità del dito: serve precisione.
struct ColorWheelView: View {
    let title: String
    let position: Vec2
    let onBegin: () -> Void
    let onChange: (Vec2) -> Void
    let onEnd: () -> Void
    @State private var start: Vec2?

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let radius = min(geometry.size.width, geometry.size.height) / 2
                ZStack {
                    Circle()
                        .fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                        .opacity(0.55)
                    Circle().fill(RadialGradient(colors: [.gray, .clear], center: .center, startRadius: 0, endRadius: radius))
                    Circle()
                        .strokeBorder(Color.white, lineWidth: 2)
                        .frame(width: 16, height: 16)
                        .offset(x: position.x * radius, y: position.y * radius)
                }
                .frame(width: radius * 2, height: radius * 2)
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
                    if start == nil { start = position; onBegin() }
                    guard let start else { return }
                    var p = Vec2(start.x + Double(drag.translation.width / radius) / 3,
                                 start.y + Double(drag.translation.height / radius) / 3)
                    let length = (p.x * p.x + p.y * p.y).squareRoot()
                    if length > 1 { p = Vec2(p.x / length, p.y / length) }
                    onChange(p)
                }.onEnded { _ in
                    start = nil
                    onEnd()
                })
                .onTapGesture(count: 2) { onBegin(); onChange(.zero); onEnd() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(title).font(.caption2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ruota \(title)")
    }
}

/// Curva modificabile: tocca per aggiungere un punto, trascina, doppio tocco per toglierlo.
struct CurveEditor: View {
    let points: [Vec2]
    let color: Color
    /// Con ascisse fisse (velocità) i punti si muovono solo in verticale.
    var fixedX = false
    let evaluate: (Double) -> Double
    let onBegin: () -> Void
    let onChange: ([Vec2]) -> Void
    let onEnd: () -> Void
    @State private var active: Int?
    @State private var base: [Vec2] = []

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            SwiftUI.Canvas { context, size in
                var grid = Path()
                for i in 1..<4 {
                    let x = size.width * CGFloat(i) / 4, y = size.height * CGFloat(i) / 4
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 1)
                var line = Path()
                for i in 0...80 {
                    let x = Double(i) / 80, y = min(max(evaluate(x), 0), 1)
                    let p = CGPoint(x: x * Double(size.width), y: (1 - y) * Double(size.height))
                    if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
                }
                context.stroke(line, with: .color(color), lineWidth: 2)
                for p in points {
                    let center = CGPoint(x: p.x * Double(size.width), y: (1 - p.y) * Double(size.height))
                    let r = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
                    context.fill(Path(ellipseIn: r), with: .color(.white))
                }
            }
            .background(Color.white.opacity(0.06))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if active == nil { grab(drag.startLocation, in: size) }
                guard let i = active, base.indices.contains(i) else { return }
                var next = base
                let moved = Vec2(Double(drag.translation.width / size.width), Double(drag.translation.height / size.height))
                let y: Double = min(max(base[i].y - moved.y, 0), 1)
                if fixedX || i == 0 || i == base.count - 1 {
                    next[i] = Vec2(base[i].x, y)         // gli estremi restano sui bordi
                } else {
                    let low: Double = base[i - 1].x + 0.02, high: Double = base[i + 1].x - 0.02
                    next[i] = Vec2(min(max(base[i].x + moved.x, low), high), y)
                }
                onChange(next)
            }.onEnded { _ in
                active = nil
                onEnd()
            })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                guard !fixedX, let i = nearest(tap.location, in: size), i > 0, i < points.count - 1 else { return }
                var next = points
                next.remove(at: i)
                onBegin(); onChange(next); onEnd()
            })
        }
        .accessibilityLabel("Editor della curva")
    }

    private func nearest(_ p: CGPoint, in size: CGSize) -> Int? {
        let width = Double(size.width), height = Double(size.height)
        var best: Int?
        var bestDistance: Double = 28
        for (i, point) in points.enumerated() {
            let dx: Double = point.x * width - Double(p.x)
            let dy: Double = (1 - point.y) * height - Double(p.y)
            let distance: Double = (dx * dx + dy * dy).squareRoot()
            if distance < bestDistance { best = i; bestDistance = distance }
        }
        return best
    }

    private func grab(_ p: CGPoint, in size: CGSize) {
        onBegin()
        base = points
        if let i = nearest(p, in: size) { active = i; return }
        if fixedX {
            let touch = Double(p.x / size.width)
            active = points.indices.min { (points[$0].x - touch).magnitude < (points[$1].x - touch).magnitude }
            return
        }
        guard points.count < 12 else { return }
        let x: Double = min(max(Double(p.x / size.width), 0.02), 0.98)
        let i = points.firstIndex { $0.x > x } ?? points.count - 1
        base.insert(Vec2(x, min(max(evaluate(x), 0), 1)), at: i)
        active = i
    }
}

/// Cornice comune dei pannelli.
struct PanelFrame<Content: View>: View {
    let session: EditorSession
    let title: String
    var onReset: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Button("Azzera") { onReset?() }
                    .disabled(onReset == nil)
                    .opacity(onReset == nil ? 0 : 1)
                Spacer()
                Text(title).font(.subheadline)
                Spacer()
                Button("Fatto") { session.tool = nil }
            }
            .font(.footnote)
            .frame(minHeight: 40)
            ScrollView {
                VStack(spacing: 8) { content }
                    .padding(.bottom, 12)
            }
        }
        .padding(.horizontal)
        .background(Color.white.opacity(0.07))
    }
}
