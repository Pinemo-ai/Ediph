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
        let style = frame.style, size = max(4, style.size * canvasWidth)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch style.alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        let string = NSMutableAttributedString(string: frame.string.isEmpty ? " " : frame.string, attributes: [
            .font: font(style, size: size), .foregroundColor: color(style.color), .paragraphStyle: paragraph,
        ])
        if let index = frame.highlightedWord {
            var position = 0
            for (i, word) in frame.string.components(separatedBy: " ").enumerated() {
                let length = (word as NSString).length
                if i == index {
                    string.addAttribute(.foregroundColor, value: color(style.highlight),
                                        range: NSRange(location: position, length: length))
                }
                position += length + 1
            }
        }
        // I caratteri non ancora "battuti" restano nel testo, invisibili: la riga non si muove.
        var hidden: NSRange?
        if frame.visibleCharacters < frame.string.count {
            let shown = (String(frame.string.prefix(frame.visibleCharacters)) as NSString).length
            let range = NSRange(location: shown, length: string.length - shown)
            string.addAttribute(.foregroundColor, value: UIColor.clear, range: range)
            hidden = range
        }

        let limit = CGSize(width: canvasWidth * 0.88, height: .greatestFiniteMagnitude)
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let bounds = string.boundingRect(with: limit, options: options, context: nil)
        let padding = size * 0.45
        let box = CGSize(width: ceil(bounds.width + padding * 2), height: ceil(bounds.height + padding * 2))
        let textRect = CGRect(x: padding, y: padding, width: ceil(bounds.width), height: ceil(bounds.height))

        return draw(size: box, density: 1.5, device: device) { context in
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            if style.background.a > 0 {
                color(style.background).setFill()
                UIBezierPath(roundedRect: CGRect(origin: .zero, size: box).insetBy(dx: size * 0.1, dy: size * 0.15),
                             cornerRadius: size * 0.25).fill()
            }
            if style.hasShadow {
                // L'ombra ignora il ribaltamento del contesto: verso il basso è negativo.
                context.setShadow(offset: CGSize(width: 0, height: -size * 0.06), blur: size * 0.24,
                                  color: UIColor.black.withAlphaComponent(0.55).cgColor)
            }
            if style.strokeWidth > 0 {
                // Prima il contorno, poi il testo sopra: il contorno non mangia le lettere.
                let outline = NSMutableAttributedString(attributedString: string)
                let all = NSRange(location: 0, length: outline.length)
                outline.addAttribute(.foregroundColor, value: color(style.strokeColor), range: all)
                outline.addAttribute(.strokeColor, value: color(style.strokeColor), range: all)
                outline.addAttribute(.strokeWidth, value: -style.strokeWidth * 200, range: all)
                if let hidden {
                    outline.addAttribute(.foregroundColor, value: UIColor.clear, range: hidden)
                    outline.addAttribute(.strokeColor, value: UIColor.clear, range: hidden)
                }
                outline.draw(with: textRect, options: options, context: nil)
                context.setShadow(offset: .zero, blur: 0, color: nil)
            }
            string.draw(with: textRect, options: options, context: nil)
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
