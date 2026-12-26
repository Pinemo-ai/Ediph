import EditorCore
import RenderEngine
import SwiftUI
import UniformTypeIdentifiers

struct ColorPanel: View {
    enum Tab: String, CaseIterable { case looks = "Filtri", base = "Base", wheels = "Ruote", curves = "Curve", hsl = "HSL", lut = "LUT" }

    let session: EditorSession
    @State private var tab = Tab.looks
    @State private var group = Look.Group.film
    @State private var channel = "rgb"
    @State private var band = 0
    @State private var picksLUT = false
    @State private var exported: URL?

    var body: some View {
        PanelFrame(session: session, title: "Colore", onReset: reset) {
            ChoiceRow(options: Tab.allCases.map { ($0.rawValue, $0) }, selection: tab) { tab = $0 }
            switch tab {
            case .looks: looks
            case .base: base
            case .wheels: wheels
            case .curves: curves
            case .hsl: hsl
            case .lut: lut
            }
        }
        .fileImporter(isPresented: $picksLUT, allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data]) { result in
            do {
                try MediaImporter.addLUT(try result.get(), to: session)
            } catch {
                session.show(error)
            }
        }
    }

    private func reset() {
        let kind: Effect.Kind? = switch tab {
        case .looks: .look
        case .base, .wheels: nil
        case .curves: .curves
        case .hsl: .hsl
        case .lut: .lut
        }
        let isBase = tab == .base
        session.editClip { clip in
            if let kind { clip.removeEffect(kind); return }
            clip.editEffect(.colorGrade) { effect in
                let wheels = ["lift.", "gamma.", "gain."]
                effect.parameters = effect.parameters.filter { key, _ in
                    wheels.contains { key.hasPrefix($0) } == isBase
                }
            }
        }
    }

    // MARK: Base

    private static let controls: [(title: String, key: String, range: ClosedRange<Double>, fallback: Double)] = [
        ("Esposizione", "exposure", -3...3, 0), ("Contrasto", "contrast", 0.5...1.5, 1),
        ("Saturazione", "saturation", 0...2, 1), ("Temperatura", "temperature", -1...1, 0),
    ]

    @ViewBuilder private var looks: some View {
        let current = session.selectedClip?.effect(.look)?.resource
        ChoiceRow(options: Look.Group.allCases.map { ($0.rawValue, $0) }, selection: group) { group = $0 }
        ChoiceRow(options: Look.all.filter { $0.group == group }.map { ($0.name, $0.name) }, selection: current) { name in
            session.editClip { clip in
                if clip.effect(.look)?.resource == name { clip.removeEffect(.look); return }
                clip.editEffect(.look) {
                    $0.resource = name
                    $0.parameters["amount"] = $0.parameters["amount"] ?? .init(0.8)
                }
            }
        }
        if current != nil {
            ParameterSlider(session: session, title: "Intensità", value: session.parameter(.look, "amount", default: 0.8),
                            range: 0...1, fallback: 0.8) { session.setParameter(.look, "amount", $0) }
        }
        if session.selectedClip?.media != nil {
            Group {
                Button("Correzione automatica", systemImage: "wand.and.rays") { session.correctColorsAutomatically() }.frame(minHeight: 44)
                Button("Uguaglia alla clip precedente", systemImage: "square.on.square") { session.matchPreviousClip() }.frame(minHeight: 44)
                ColorSourceButton(session: session).frame(minHeight: 44)
            }
            .font(.footnote)
            .disabled(session.job != nil)
        }
    }

    @ViewBuilder private var base: some View {
        ForEach(Self.controls, id: \.key) { c in
            ParameterSlider(session: session, title: c.title, value: session.parameter(.colorGrade, c.key, default: c.fallback),
                            range: c.range, fallback: c.fallback) { session.setParameter(.colorGrade, c.key, $0) }
        }
    }

    // MARK: Ruote (lift, gamma, gain)

    private struct Wheel {
        var title: String, key: String
        var neutral: Double, strength: Double
    }
    private static let wheelList = [
        Wheel(title: "Ombre", key: "lift", neutral: 0, strength: 0.25),
        Wheel(title: "Mezzitoni", key: "gamma", neutral: 1, strength: 0.4),
        Wheel(title: "Luci", key: "gain", neutral: 1, strength: 0.4),
    ]

    private func rgb(_ w: Wheel) -> [Double] {
        ["r", "g", "b"].map { session.parameter(.colorGrade, "\(w.key).\($0)", default: w.neutral) }
    }

    /// I tre canali si leggono come livello comune più uno scostamento a somma nulla.
    private func write(_ w: Wheel, level: Double, position: Vec2) {
        let offset = ColorWheel.offset(position)
        let values = offset.map { level + $0 * w.strength }
        session.dragClip { clip, local in
            clip.editEffect(.colorGrade) { effect in
                for (k, name) in ["r", "g", "b"].enumerated() {
                    let key = "\(w.key).\(name)"
                    var p = effect.parameters[key] ?? EditorCore.Animatable(w.neutral)
                    p.set(values[k], at: local)
                    effect.parameters[key] = p
                }
            }
        }
    }

    private var wheels: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                ForEach(Self.wheelList, id: \.key) { w in
                    let value = rgb(w), level = value.reduce(0, +) / 3
                    ColorWheelView(title: w.title,
                                   position: ColorWheel.position(value.map { ($0 - level) / w.strength }),
                                   onBegin: { session.beginInteraction() },
                                   onChange: { write(w, level: level, position: $0) },
                                   onEnd: { session.endInteraction() })
                }
            }
            .frame(height: 120)
            ForEach(Self.wheelList, id: \.key) { w in
                let value = rgb(w), level = value.reduce(0, +) / 3
                ParameterSlider(session: session, title: w.title, value: level,
                                range: (w.neutral - 0.4)...(w.neutral + (w.neutral == 0 ? 0.4 : 0.8)), fallback: w.neutral) {
                    write(w, level: $0, position: ColorWheel.position(value.map { ($0 - level) / w.strength }))
                }
            }
        }
    }

    // MARK: Curve

    private var curves: some View {
        let points = session.selectedClip?.effect(.curves)?.curves?[channel] ?? ToneCurve.identity
        let curve = ToneCurve(points)
        let color: Color = switch channel {
        case "r": .red
        case "g": .green
        case "b": .blue
        default: .white
        }
        return VStack(spacing: 8) {
            ChoiceRow(options: [("RGB", "rgb"), ("Rosso", "r"), ("Verde", "g"), ("Blu", "b")], selection: channel) { channel = $0 }
            CurveEditor(points: points, color: color, evaluate: { curve.value($0) },
                        onBegin: { session.beginInteraction() },
                        onChange: { new in
                            let channel = channel
                            session.dragClip { clip, _ in
                                clip.editEffect(.curves) { effect in
                                    var all = effect.curves ?? [:]
                                    all[channel] = new
                                    effect.curves = all
                                }
                            }
                        },
                        onEnd: { session.endInteraction() })
                .frame(height: 180)
        }
    }

    // MARK: HSL

    private var hsl: some View {
        VStack(spacing: 8) {
            ChoiceRow(options: ColorCube.bands.enumerated().map { ($0.element, $0.offset) }, selection: band) { band = $0 }
            ForEach([("Tinta", "h"), ("Saturazione", "s"), ("Luminosità", "l")], id: \.1) { title, key in
                ParameterSlider(session: session, title: title, value: session.parameter(.hsl, "\(key)\(band)", default: 0),
                                range: -1...1, fallback: 0) { session.setParameter(.hsl, "\(key)\(band)", $0) }
            }
        }
    }

    // MARK: LUT

    private var lut: some View {
        VStack(spacing: 10) {
            if session.selectedClip?.effect(.lut)?.resource != nil {
                ParameterSlider(session: session, title: "Intensità", value: session.parameter(.lut, "amount", default: 1),
                                range: 0...1, fallback: 1) { session.setParameter(.lut, "amount", $0) }
            }
            Button("Importa file .cube", systemImage: "square.and.arrow.down") { picksLUT = true }
                .frame(minHeight: 44)
            if let exported {
                ShareLink("Condividi la LUT creata", item: exported).frame(minHeight: 44)
            } else {
                Button("Crea una LUT da curve e HSL", systemImage: "cube", action: export)
                    .frame(minHeight: 44)
                    .disabled(session.selectedClip?.cubeRecipe == nil)
            }
        }
        .onChange(of: session.selectedClip?.cubeRecipe) { exported = nil }
    }

    /// Esporta solo ciò che una LUT può descrivere: curve, HSL e l'eventuale LUT di partenza.
    private func export() {
        guard let recipe = session.selectedClip?.cubeRecipe else { return }
        let folder = session.store.folder(session.project.id), name = session.project.name
        session.run("Creazione della LUT") {
            exported = try await Task.detached { () -> URL in
                var source: CubeLUT?
                if let path = recipe.lutPath {
                    source = try CubeLUT(text: String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8))
                }
                let lut = CubeLUT(title: name, size: ColorCube.size, values: ColorCube.bake(recipe, lut: source))
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("LUT.cube")
                try lut.text().write(to: url, atomically: true, encoding: .utf8)
                return url
            }.value
        }
    }
}
