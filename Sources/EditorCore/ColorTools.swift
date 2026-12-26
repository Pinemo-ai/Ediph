import Foundation

// MARK: - Curva tonale

/// Curva monotona per punti (Fritsch-Carlson): passa per i punti senza oscillare,
/// quindi non crea inversioni tonali tra un punto e l'altro.
public struct ToneCurve: Sendable {
    private let x: [Double], y: [Double], m: [Double]
    public static let identity = [Vec2(0, 0), Vec2(1, 1)]

    public init(_ points: [Vec2]) {
        var p: [Vec2] = []
        for q in points.sorted(by: { $0.x < $1.x }) where p.last.map({ q.x - $0.x > 1e-4 }) ?? true { p.append(q) }
        if p.count < 2 { p = Self.identity }
        x = p.map(\.x)
        y = p.map(\.y)
        let n = p.count
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { d[i] = (p[i + 1].y - p[i].y) / (p[i + 1].x - p[i].x) }
        var t = [Double](repeating: 0, count: n)
        t[0] = d[0]
        t[n - 1] = d[n - 2]
        if n > 2 { for i in 1..<(n - 1) { t[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2 } }
        for i in 0..<(n - 1) {
            if d[i] == 0 { t[i] = 0; t[i + 1] = 0; continue }
            let a = t[i] / d[i], b = t[i + 1] / d[i], s = a * a + b * b
            if s > 9 { let k = 3 / s.squareRoot(); t[i] = k * a * d[i]; t[i + 1] = k * b * d[i] }
        }
        m = t
    }

    public func value(_ v: Double) -> Double {
        if v <= x[0] { return y[0] }
        if v >= x[x.count - 1] { return y[y.count - 1] }
        var i = 0
        while v > x[i + 1] { i += 1 }
        let h = x[i + 1] - x[i], t = (v - x[i]) / h, t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * y[i] + (t3 - 2 * t2 + t) * h * m[i]
            + (3 * t2 - 2 * t3) * y[i + 1] + (t3 - t2) * h * m[i + 1]
    }
}

// MARK: - File .cube

public struct CubeLUT: Hashable, Sendable {
    public enum ParseError: Error, Equatable, Sendable { case missingSize, unsupported1D, wrongCount(expected: Int, found: Int) }

    public var title: String
    public var size: Int
    /// RGB, con il rosso che varia più velocemente (come nel formato .cube).
    public var values: [Float]

    public init(title: String, size: Int, values: [Float]) {
        self.title = title
        self.size = size
        self.values = values
    }

    public init(text: String) throws {
        var title = "LUT", size = 0
        var low = [0.0, 0, 0], high = [1.0, 1, 1]
        var values: [Float] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts[0] {
            case "TITLE": title = line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            case "LUT_3D_SIZE": size = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            case "LUT_1D_SIZE": throw ParseError.unsupported1D
            case "DOMAIN_MIN": low = parts.dropFirst().compactMap { Double($0) }
            case "DOMAIN_MAX": high = parts.dropFirst().compactMap { Double($0) }
            default:
                let numbers = parts.compactMap { Float($0) }
                if numbers.count == 3 { values += numbers }
            }
        }
        guard (2...128).contains(size) else { throw ParseError.missingSize }
        guard values.count == size * size * size * 3 else {
            throw ParseError.wrongCount(expected: size * size * size, found: values.count / 3)
        }
        self.init(title: title, size: size, values: values)
        self.low = low.count == 3 ? low : [0, 0, 0]
        self.high = high.count == 3 ? high : [1, 1, 1]
    }

    private var low = [0.0, 0, 0], high = [1.0, 1, 1]

    public func text() -> String {
        var out = "TITLE \"\(title)\"\nLUT_3D_SIZE \(size)\n"
        for i in stride(from: 0, to: values.count, by: 3) {
            out += String(format: "%.6f %.6f %.6f\n", Double(values[i]), Double(values[i + 1]), Double(values[i + 2]))
        }
        return out
    }

    /// Interpolazione trilineare.
    public func apply(_ c: [Double]) -> [Double] {
        let n = Double(size - 1)
        var i0 = [0, 0, 0], f = [0.0, 0, 0]
        for k in 0..<3 {
            let v = min(max((c[k] - low[k]) / max(high[k] - low[k], 1e-9), 0), 1) * n
            i0[k] = min(Int(v), size - 2)
            f[k] = v - Double(i0[k])
        }
        var out = [0.0, 0, 0]
        for b in 0...1 { for g in 0...1 { for r in 0...1 {
            let w = (r == 1 ? f[0] : 1 - f[0]) * (g == 1 ? f[1] : 1 - f[1]) * (b == 1 ? f[2] : 1 - f[2])
            if w == 0 { continue }
            let o = 3 * (i0[0] + r + size * (i0[1] + g + size * (i0[2] + b)))
            for k in 0..<3 { out[k] += w * Double(values[o + k]) }
        } } }
        return out
    }
}

// MARK: - Cubo unico

/// Curve, HSL e LUT si riducono a un solo cubo 33³: lo shader fa una lettura per pixel
/// qualunque sia il numero di regolazioni attive.
public enum ColorCube {
    public static let size = 33
    public static let bands = ["Rossi", "Gialli", "Verdi", "Ciano", "Blu", "Magenta"]

    /// Ciò che determina il cubo. Due clip con la stessa ricetta condividono la texture.
    public struct Recipe: Hashable, Sendable {
        public var hue = [Double](repeating: 0, count: 6)          // -1...1 = ±60°
        public var saturation = [Double](repeating: 0, count: 6)   // -1...1
        public var luminance = [Double](repeating: 0, count: 6)    // -1...1
        public var curves: [String: [Vec2]] = [:]
        public var lutPath: String?
        public var lutIntensity = 1.0
        public var look: String?
        public var lookIntensity = 1.0
        public init() {}

        public var isIdentity: Bool {
            hue.allSatisfy { $0 == 0 } && saturation.allSatisfy { $0 == 0 } && luminance.allSatisfy { $0 == 0 }
                && curves.values.allSatisfy { $0 == ToneCurve.identity } && (lutPath == nil || lutIntensity == 0)
                && (look == nil || lookIntensity == 0)
        }
    }

    public static func bake(_ recipe: Recipe, lut: CubeLUT?) -> [Float] {
        let all = ToneCurve(recipe.curves["rgb"] ?? ToneCurve.identity)
        let each = ["r", "g", "b"].map { ToneCurve(recipe.curves[$0] ?? ToneCurve.identity) }
        let look = recipe.look.flatMap(Look.named)
        let n = Double(size - 1)
        var out = [Float]()
        out.reserveCapacity(size * size * size * 3)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            var c = [Double(r) / n, Double(g) / n, Double(b) / n]
            for k in 0..<3 { c[k] = min(max(each[k].value(min(max(all.value(c[k]), 0), 1)), 0), 1) }
            c = adjustBands(c, recipe)
            if let look, recipe.lookIntensity > 0 {
                let l = look.apply(c)
                for k in 0..<3 { c[k] += (l[k] - c[k]) * recipe.lookIntensity }
            }
            if let lut, recipe.lutIntensity > 0 {
                let l = lut.apply(c)
                for k in 0..<3 { c[k] += (l[k] - c[k]) * recipe.lutIntensity }
            }
            for v in c { out.append(Float(min(max(v, 0), 1))) }
        } } }
        return out
    }

    static func adjustBands(_ c: [Double], _ recipe: Recipe) -> [Double] {
        var (h, s, l) = toHSL(c)
        guard s > 1e-6 else { return c }        // i grigi non hanno tinta: restano neutri
        var dh = 0.0, ds = 0.0, dl = 0.0
        for i in 0..<6 {
            var d = abs(h - Double(i) / 6)
            d = min(d, 1 - d) * 6
            let w = max(0, 1 - d)               // peso a triangolo: le fasce vicine si fondono
            dh += w * recipe.hue[i]
            ds += w * recipe.saturation[i]
            dl += w * recipe.luminance[i]
        }
        if dh == 0, ds == 0, dl == 0 { return c }
        h = (h + dh / 6 + 1).truncatingRemainder(dividingBy: 1)
        l = min(max(l + dl * 0.25 * s, 0), 1)
        s = min(max(s * (1 + ds), 0), 1)
        return toRGB(h, s, l)
    }

    static func toHSL(_ c: [Double]) -> (Double, Double, Double) {
        let hi = max(c[0], c[1], c[2]), lo = min(c[0], c[1], c[2]), d = hi - lo, l = (hi + lo) / 2
        guard d > 1e-9 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        if hi == c[0] { h = (c[1] - c[2]) / d } else if hi == c[1] { h = (c[2] - c[0]) / d + 2 } else { h = (c[0] - c[1]) / d + 4 }
        h /= 6
        return (h < 0 ? h + 1 : h, min(s, 1), l)
    }

    static func toRGB(_ h: Double, _ s: Double, _ l: Double) -> [Double] {
        let c = (1 - abs(2 * l - 1)) * s, m = l - c / 2
        return [0.0, 4, 2].map { o in
            let k = (h * 6 + o).truncatingRemainder(dividingBy: 6)
            return m + c * min(max(abs(k - 3) - 1, 0), 1)
        }
    }
}

extension Clip {
    public var cubeRecipe: ColorCube.Recipe? {
        var r = ColorCube.Recipe()
        if let e = effect(.hsl) {
            for i in 0..<6 {
                r.hue[i] = e.parameters["h\(i)"]?.base ?? 0
                r.saturation[i] = e.parameters["s\(i)"]?.base ?? 0
                r.luminance[i] = e.parameters["l\(i)"]?.base ?? 0
            }
        }
        r.curves = effect(.curves)?.curves ?? [:]
        if let e = effect(.lut) {
            r.lutPath = e.resource
            r.lutIntensity = e.parameters["amount"]?.base ?? 1
        }
        if let e = effect(.look) {
            r.look = e.resource
            r.lookIntensity = e.parameters["amount"]?.base ?? 1
        }
        return r.isIdentity ? nil : r
    }
}

/// Ruota colore: la posizione del cursore (cerchio unitario) diventa uno scostamento RGB a somma nulla.
public enum ColorWheel {
    public static func offset(_ p: Vec2) -> [Double] {
        let length = min((p.x * p.x + p.y * p.y).squareRoot(), 1), angle = atan2(p.y, p.x)
        return [0.0, 2, 4].map { length * cos(angle - $0 * .pi / 3) }
    }
    public static func position(_ rgb: [Double]) -> Vec2 {
        // Inversa di `offset`, sfruttando la somma nulla delle componenti.
        Vec2((2 * rgb[0] - rgb[1] - rgb[2]) / 3, (rgb[1] - rgb[2]) / 3.0.squareRoot())
    }
}
