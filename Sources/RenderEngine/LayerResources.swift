import CoreGraphics
import CoreVideo
import EditorCore
import Foundation
import ImageIO
import Metal
import UIKit
import Vision

/// Texture che non arrivano dal decodificatore: testi, immagini, cubi colore, maschere persona.
/// Condiviso tra anteprima ed export, che girano su thread diversi: ogni accesso è protetto.
final class LayerResources: @unchecked Sendable {
    static let shared = LayerResources()

    /// `size` è la misura logica in pixel del canvas; la texture può essere più densa.
    struct Picture {
        var texture: any MTLTexture
        var size: Vec2
    }

    private struct Entry<Value> {
        var value: Value
        var lastUse: Int
    }
    private let lock = NSRecursiveLock()
    private var clock = 0
    private var pictures: [AnyHashable: Entry<Picture>] = [:]
    private var cubes: [AnyHashable: Entry<any MTLTexture>] = [:]
    private var luts: [URL: CubeLUT] = [:]
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()

    private init() {
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { [weak self] _ in self?.purge() }
    }

    func purge() {
        lock.withLock {
            pictures.removeAll()
            cubes.removeAll()
            luts.removeAll()
        }
    }

    /// Restituisce il valore in cache o lo crea; oltre `limit` elimina il meno usato.
    private func cached<V>(_ key: AnyHashable, in path: ReferenceWritableKeyPath<LayerResources, [AnyHashable: Entry<V>]>,
                           limit: Int, make: () -> V?) -> V? {
        lock.withLock {
            clock += 1
            if let hit = self[keyPath: path][key] {
                self[keyPath: path][key]?.lastUse = clock
                return hit.value
            }
            guard let value = make() else { return nil }
            if self[keyPath: path].count >= limit,
               let oldest = self[keyPath: path].min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
                self[keyPath: path][oldest] = nil
            }
            self[keyPath: path][key] = .init(value: value, lastUse: clock)
            return value
        }
    }

    // MARK: Immagini

    func image(at url: URL, device: any MTLDevice) -> Picture? {
        cached(url, in: \.pictures, limit: 48) {
            // 4096 px di lato bastano per l'export 4K e non esauriscono la memoria con foto da 48 MP.
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let size = CGSize(width: image.width, height: image.height)
            return Self.draw(size: size, density: 1, device: device) { context in
                // Il contesto ha l'asse verticale verso il basso: per CGImage va ribaltato.
                context.translateBy(x: 0, y: size.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: size))
            }
        }
    }

    // MARK: Testo

    private struct TextKey: Hashable {
        var frame: TextFrame
        var width: Double
    }

    func text(_ frame: TextFrame, canvasWidth: Double, device: any MTLDevice) -> Picture? {
        cached(TextKey(frame: frame, width: canvasWidth), in: \.pictures, limit: 48) {
            Self.drawText(frame, canvasWidth: canvasWidth, device: device)
        }
    }

    static func font(_ style: TextStyle, size: Double) -> UIFont {
        let weight: UIFont.Weight = switch style.weight {
        case .regular: .regular
        case .semibold: .semibold
        case .black: .black
        }
        let design: UIFontDescriptor.SystemDesign = switch style.design {
        case .standard: .default
        case .rounded: .rounded
        case .serif: .serif
        case .mono: .monospaced
        }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    private static func color(_ c: RGBA) -> UIColor { UIColor(red: c.r, green: c.g, blue: c.b, alpha: c.a) }

    private static func drawText(_ frame: TextFrame, canvasWidth: Double, device: any MTLDevice) -> Picture? {
        // Tutto in CGFloat e a passi brevi: mescolare Double e CGFloat nella stessa espressione
        // può superare il tempo massimo concesso dal compilatore.
        let style = frame.style
        let size = CGFloat(max(4, style.size * canvasWidth))
        let glow = CGFloat(style.glow ?? 0)
        let depth: CGFloat = CGFloat(style.depth ?? 0) * size
        let strokeWidth = CGFloat(style.strokeWidth)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch style.alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        // Lettere che si alzano e si abbassano: la riga ha altezza fissa, così il blocco non sobbalza.
        let moves = style.animation == .wave || style.animation == .letters
        if moves {
            paragraph.minimumLineHeight = size * 1.5
            paragraph.maximumLineHeight = size * 1.5
        }

        // Il cursore occupa sempre il suo posto, anche quando è spento.
        var text = frame.string.isEmpty ? " " : frame.string
        var visible = frame.visibleCharacters
        var cursor: NSRange?
        if style.animation == .cursor {
            let head = String(text.prefix(visible))
            text = "\(head)|\(text.dropFirst(visible))"
            cursor = NSRange(location: (head as NSString).length, length: 1)
            visible += 1
        }
        let shown = (String(text.prefix(visible)) as NSString).length, total = (text as NSString).length
        let hidden: NSRange? = shown < total ? NSRange(location: shown, length: total - shown) : nil

        let letters = font(style, size: Double(size))
        /// Il testo con un riempimento e un contorno, e con lo stato di ogni lettera.
        func layer(fill: UIColor, stroke: UIColor?, width: CGFloat, highlights: Bool) -> NSAttributedString {
            let string = NSMutableAttributedString(string: text, attributes: [
                .font: letters, .foregroundColor: fill, .paragraphStyle: paragraph,
            ])
            let all = NSRange(location: 0, length: total)
            if let spacing = style.spacing { string.addAttribute(.kern, value: CGFloat(spacing) * size, range: all) }
            if let stroke {
                string.addAttribute(.strokeColor, value: stroke, range: all)
                string.addAttribute(.strokeWidth, value: width, range: all)
            }
            if highlights, let index = frame.highlightedWord {
                var position = 0
                for (i, word) in text.components(separatedBy: CharacterSet(charactersIn: " \n")).enumerated() {
                    let length = (word as NSString).length
                    if i == index || (style.fillsWords == true && i < index) {
                        string.addAttribute(.foregroundColor, value: color(style.highlight), range: NSRange(location: position, length: length))
                    }
                    position += length + 1
                }
            }
            if frame.letterProgress != nil || frame.wave != nil {
                var position = 0
                for (i, letter) in text.enumerated() {
                    let range = NSRange(location: position, length: (String(letter) as NSString).length)
                    position += range.length
                    if let wave = frame.wave {
                        let angle: Double = wave * 2 * Double.pi - Double(i) * 0.7
                        let lift: CGFloat = CGFloat(sin(angle)) * size * 0.14
                        string.addAttribute(.baselineOffset, value: lift, range: range)
                    }
                    if let progress = frame.letterProgress {
                        let arrived: Double = (progress - Double(i)) / 3
                        let here = CGFloat(min(max(arrived, 0), 1))
                        let rest: CGFloat = 1 - here
                        let drop: CGFloat = -size * 0.45 * rest * rest
                        string.addAttribute(.baselineOffset, value: drop, range: range)
                        if here < 1 {
                            string.addAttribute(.foregroundColor, value: fill.withAlphaComponent(here), range: range)
                            if let stroke { string.addAttribute(.strokeColor, value: stroke.withAlphaComponent(here), range: range) }
                        }
                    }
                }
            }
            // I caratteri non ancora "battuti" restano nel testo, invisibili: la riga non si muove.
            let invisible: [NSRange?] = [hidden, frame.showsCursor ? nil : cursor]
            for case let range? in invisible {
                string.addAttribute(.foregroundColor, value: UIColor.clear, range: range)
                string.addAttribute(.strokeColor, value: UIColor.clear, range: range)
            }
            return string
        }

        let isHollow = style.isHollow == true
        let strokeColor = color(style.strokeColor)
        let main: NSAttributedString
        if isHollow {
            main = layer(fill: UIColor.clear, stroke: strokeColor, width: max(strokeWidth, 0.02) * 100, highlights: false)
        } else {
            main = layer(fill: color(style.color), stroke: nil, width: 0, highlights: true)
        }
        var outline: NSAttributedString?
        if strokeWidth > 0, !isHollow {
            outline = layer(fill: strokeColor, stroke: strokeColor, width: -strokeWidth * 200, highlights: false)
        }

        let limit = CGSize(width: CGFloat(canvasWidth) * 0.88, height: CGFloat.greatestFiniteMagnitude)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var bounds = main.boundingRect(with: limit, options: options, context: nil).size
        // L'indicatore della nota ha misure costanti: il testo cambia, il riquadro no.
        let showsPitch = frame.cents != nil || frame.curve != nil
        let gaugeHeight: CGFloat = frame.cents != nil ? size * 0.55 : 0
        let curveHeight: CGFloat = frame.curve != nil ? size * 1.3 : 0
        let pitchHeight: CGFloat = gaugeHeight + curveHeight
        if showsPitch { bounds.width = max(bounds.width, size * 3.4) }
        let margin: CGFloat = 0.45 + 0.5 * glow
        let padding: CGFloat = size * margin + depth
        let textSize = CGSize(width: bounds.width.rounded(.up), height: bounds.height.rounded(.up))
        let boxWidth: CGFloat = bounds.width + padding * 2
        let boxHeight: CGFloat = bounds.height + padding * 2 + pitchHeight
        let box = CGSize(width: boxWidth.rounded(.up), height: boxHeight.rounded(.up))
        let textRect = CGRect(origin: CGPoint(x: padding, y: padding), size: textSize)

        return draw(size: box, density: 1.5, device: device) { context in
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            if style.background.a > 0 {
                color(style.background).setFill()
                let plate = CGRect(origin: .zero, size: box).insetBy(dx: size * 0.1, dy: size * 0.15)
                UIBezierPath(roundedRect: plate, cornerRadius: size * 0.25).fill()
            }
            if let marker = style.marker {
                // Una fascia per riga, larga quanto le parole visibili.
                let whole = layer(fill: UIColor.black, stroke: nil, width: 0, highlights: false)
                let part = whole.attributedSubstring(from: NSRange(location: 0, length: shown))
                let line: CGFloat = letters.lineHeight
                let used: CGSize = part.boundingRect(with: limit, options: options, context: nil).size
                let isSingle = used.height < line * 1.5
                let rows = max(1, Int((used.height / line).rounded()))
                color(marker).setFill()
                for row in 0..<rows {
                    let width: CGFloat = row == 0 && isSingle ? used.width : textRect.width
                    let x: CGFloat = switch style.alignment {
                    case .left: textRect.minX
                    case .center: textRect.midX - width / 2
                    case .right: textRect.maxX - width
                    }
                    let y: CGFloat = textRect.minY + CGFloat(row) * line + line * 0.12
                    let band = CGRect(x: x - size * 0.15, y: y, width: width + size * 0.3, height: line * 0.8)
                    UIBezierPath(roundedRect: band, cornerRadius: size * 0.08).fill()
                }
            }
            if depth > 0 {
                // Rilievo: copie scure scalate di un pixel, dalla più lontana alla più vicina.
                let c: RGBA = strokeWidth > 0 ? style.strokeColor : style.color
                let dark = color(RGBA(c.r * 0.35, c.g * 0.35, c.b * 0.35))
                let shade = layer(fill: dark, stroke: outline == nil ? nil : dark, width: -strokeWidth * 200, highlights: false)
                let steps = min(24, max(2, Int(depth)))
                for k in stride(from: steps, through: 1, by: -1) {
                    let d: CGFloat = depth * CGFloat(k) / CGFloat(steps)
                    shade.draw(with: textRect.offsetBy(dx: d * 0.5, dy: d), options: options, context: nil)
                }
            }
            if glow > 0 {
                // Due passate di alone, larga e stretta, del colore del contorno.
                let halos: [CGFloat] = [size * 0.6 * glow, size * 0.22 * glow]
                for blur in halos {
                    context.setShadow(offset: .zero, blur: blur, color: strokeColor.cgColor)
                    main.draw(with: textRect, options: options, context: nil)
                }
                context.setShadow(offset: .zero, blur: 0, color: nil)
            }
            if style.hasShadow {
                // L'ombra ignora il ribaltamento del contesto: verso il basso è negativo.
                context.setShadow(offset: CGSize(width: 0, height: -size * 0.06), blur: size * 0.24,
                                  color: UIColor.black.withAlphaComponent(0.55).cgColor)
            }
            if let outline {
                // Prima il contorno, poi il testo sopra: il contorno non mangia le lettere.
                outline.draw(with: textRect, options: options, context: nil)
                context.setShadow(offset: .zero, blur: 0, color: nil)
            }
            if let second = style.gradient, !isHollow, frame.highlightedWord == nil,
               let space = CGColorSpace(name: CGColorSpace.sRGB),
               let gradient = Self.gradient(from: color(style.color), to: color(second), space: space) {
                // Il testo fa da maschera alla sfumatura, in un livello a parte.
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                main.draw(with: textRect, options: options, context: nil)
                context.setBlendMode(.sourceAtop)
                context.setShadow(offset: .zero, blur: 0, color: nil)
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: textRect.minY), end: CGPoint(x: 0, y: textRect.maxY), options: [])
                context.endTransparencyLayer()
            } else {
                main.draw(with: textRect, options: options, context: nil)
            }
            if showsPitch {
                let area = CGRect(x: padding, y: textRect.maxY, width: textRect.width, height: pitchHeight)
                drawPitch(frame, size: size, area: area, gaugeHeight: gaugeHeight)
            }
        }
    }

    private static func gradient(from first: UIColor, to second: UIColor, space: CGColorSpace) -> CGGradient? {
        let colors: [CGColor] = [first.cgColor, second.cgColor]
        let locations: [CGFloat] = [0.2, 0.85]
        return CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)
    }

    /// Verde: intonato. Giallo: quasi. Rosso: fuori.
    private static func tone(_ cents: Double) -> UIColor {
        let distance: Double = cents.magnitude
        if distance <= 12 { return UIColor(red: 0.25, green: 0.85, blue: 0.4, alpha: 1) }
        if distance <= 28 { return UIColor(red: 1, green: 0.8, blue: 0.15, alpha: 1) }
        return UIColor(red: 1, green: 0.35, blue: 0.3, alpha: 1)
    }

    /// Barretta con gli angoli tondi, dato il centro.
    private static func bar(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, color: UIColor) {
        let rect = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: min(width, height) / 2).fill()
    }

    private static func drawPitch(_ frame: TextFrame, size: CGFloat, area: CGRect, gaugeHeight: CGFloat) {
        if let cents = frame.cents {
            let y: CGFloat = area.minY + gaugeHeight * 0.5
            let thick: CGFloat = size * 0.09
            let reach: CGFloat = area.width / 2 - thick
            bar(x: area.midX, y: y, width: area.width, height: thick, color: UIColor.white.withAlphaComponent(0.35))
            bar(x: area.midX, y: y, width: thick * 0.4, height: thick * 3.2, color: UIColor.white.withAlphaComponent(0.9))
            bar(x: area.midX + CGFloat(cents / 50) * reach, y: y, width: thick * 2, height: thick * 2.6, color: tone(cents))
        }
        guard let curve = frame.curve, curve.count > 1 else { return }
        let top: CGFloat = area.minY + gaugeHeight
        let height: CGFloat = area.height - gaugeHeight
        let step: CGFloat = area.width / CGFloat(curve.count - 1)
        func point(_ i: Int) -> CGPoint {
            // Finestra di dodici semitoni, centrata sulla nota corrente.
            let semitones: Float = min(max(curve[i], -6), 6)
            let level: CGFloat = 0.5 - CGFloat(semitones) / 12 * 0.9
            return CGPoint(x: area.minX + step * CGFloat(i), y: top + height * level)
        }
        for i in 1..<curve.count where curve[i] > TextFrame.silence && curve[i - 1] > TextFrame.silence {
            let path = UIBezierPath()
            path.move(to: point(i - 1))
            path.addLine(to: point(i))
            path.lineWidth = size * 0.07
            path.lineCapStyle = .round
            let offset: Float = curve[i] - curve[i].rounded()
            tone(Double(offset) * 100).setStroke()
            path.stroke()
        }
    }

    /// Contesto BGRA con origine in alto a sinistra, come UIKit e come le texture.
    private static func draw(size: CGSize, density: Double, device: any MTLDevice,
                             _ body: (CGContext) -> Void) -> Picture? {
        let k = min(density, 8192 / max(size.width, size.height, 1))
        let width = max(1, Int(size.width * k)), height = max(1, Int(size.height * k))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return false }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: k, y: -k)
            body(context)
            return true
        }
        guard drawn, let texture = MetalRenderer.makeTexture2D(device, bgra: pixels, width: width, height: height) else { return nil }
        return Picture(texture: texture, size: Vec2(Double(size.width), Double(size.height)))
    }

    // MARK: Colore

    func cube(_ recipe: ColorCube.Recipe, root: URL, device: any MTLDevice) -> (any MTLTexture)? {
        cached(recipe, in: \.cubes, limit: 12) {
            var lut: CubeLUT?
            if let path = recipe.lutPath {
                let url = root.appendingPathComponent(path)
                lut = luts[url]
                if lut == nil, let text = try? String(contentsOf: url, encoding: .utf8) {
                    lut = try? CubeLUT(text: text)
                    luts[url] = lut
                }
            }
            return MetalRenderer.makeCube(device, rgb: ColorCube.bake(recipe, lut: lut), size: ColorCube.size)
        }
    }

    // MARK: Persona

    /// Maschera della persona per questo fotogramma. nil: la clip si mostra intera.
    func personMatte(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        lock.withLock {
            let handler = VNImageRequestHandler(cvPixelBuffer: frame, options: [:])
            guard (try? handler.perform([segmentation])) != nil else { return nil }
            return segmentation.results?.first?.pixelBuffer
        }
    }
}
