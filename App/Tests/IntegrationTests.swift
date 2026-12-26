import AVFoundation
import UIKit
import XCTest
import EditorCore
@testable import RenderEngine
@testable import Ediph

/// Prove con i veri framework Apple: composizione, Metal, player, export.
/// I risultati finiscono in `App/Risultati` (il simulatore scrive sul disco del Mac).
@MainActor
final class IntegrationTests: XCTestCase {
    private static let output: URL = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Risultati", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func note(_ text: String) {
        let url = Self.output.appendingPathComponent("esito.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + "iOS \(UIDevice.current.systemVersion): \(text)\n").write(to: url, atomically: true, encoding: .utf8)
        print("ESITO: \(text)")
    }

    private func demo() async throws -> (Project, ProjectStore) {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return (try await DemoProject.make(in: store), store)
    }

    /// Strutture identiche in Swift e in Metal: se differiscono, lo shader legge numeri sbagliati.
    func testShaderLayout() {
        XCTAssertEqual(MemoryLayout<LayerUniforms>.stride, 320)
        XCTAssertEqual(MemoryLayout<TransitionUniforms>.stride, 32)
    }

    func testMetalPipelines() throws {
        do {
            _ = try MetalRenderer.shared.get()
            note("shader Metal caricati")
        } catch {
            note("ERRORE shader Metal: \(error)")
            throw error
        }
    }

    /// Fotogrammi singoli attraverso il compositor, senza player né encoder.
    func testFrames() async throws {
        let (project, store) = try await demo()
        let timeline: BuiltTimeline
        do {
            timeline = try await CompositionBuilder(mediaRoot: store.folder(project.id)).build(project)
            note("composizione costruita, \(timeline.composition.tracks.count) tracce")
        } catch {
            note("ERRORE composizione: \(error)")
            throw error
        }
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = timeline.videoComposition(for: project)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        do {
            // Il quadrato in alto a sinistra è verde in A e rosso in B: prova colore e orientamento.
            let a = try await frame(generator, at: 1, name: "fotogramma-1-clip-A")
            XCTAssertGreaterThan(a.g, 130); XCTAssertLessThan(a.r, 90)
            _ = try await frame(generator, at: 3.5, name: "fotogramma-2-transizione")
            let b = try await frame(generator, at: 5.5, name: "fotogramma-3-clip-B")
            XCTAssertGreaterThan(b.r, 130); XCTAssertLessThan(b.g, 90)
            note("compositor: A=\(a) B=\(b)")
        } catch {
            note("ERRORE compositor: \(error)")
            throw error
        }
    }

    func testExport() async throws {
        let (project, store) = try await demo()
        var failure: (any Error)?
        for (name, codec) in [("HEVC", ExportSettings.Codec.hevc), ("H.264", .h264)] {
            let url = Self.output.appendingPathComponent("export.mov")
            do {
                var settings = ExportSettings()
                settings.resolution = .hd720
                settings.codec = codec
                try await ProjectExporter(mediaRoot: store.folder(project.id))
                    .export(project, settings: settings, to: url) { _ in }
                let asset = AVURLAsset(url: url)
                let seconds = try await asset.load(.duration).seconds
                XCTAssertEqual(seconds, project.duration.seconds, accuracy: 0.15)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                XCTAssertFalse(audio.isEmpty, "export senza audio")
                note("export \(name) riuscito, \(String(format: "%.2f", seconds)) s")
                return
            } catch {
                note("export \(name) non riuscito: \(error)")
                failure = error
            }
        }
        throw try XCTUnwrap(failure)
    }

    /// La prova decisiva per iOS 27: il player accetta il compositor personalizzato?
    func testPlayback() async throws {
        let (project, store) = try await demo()
        let engine = PlaybackEngine(mediaRoot: store.folder(project.id))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        let layer = AVPlayerLayer(player: engine.player)
        layer.frame = CGRect(x: 0, y: 0, width: 360, height: 640)
        controller.view.layer.addSublayer(layer)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        engine.update(project)
        for _ in 0..<150 {
            if engine.state == .ready { break }
            if case .failed = engine.state { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        // L'errore segnalato arriva quando qualcosa disegna: si aspetta ancora un momento.
        try await Task.sleep(for: .seconds(2))
        guard engine.state == .ready else {
            note("ERRORE anteprima: \(engine.state)")
            return XCTFail("anteprima: \(engine.state)")
        }
        engine.togglePlayback()
        try await Task.sleep(for: .seconds(4))
        let reached = engine.currentTime.seconds
        note("anteprima pronta, primo fotogramma \(layer.isReadyForDisplay ? "visibile" : "NON visibile"), "
            + "dopo 4 s di play il cursore è a \(String(format: "%.2f", reached)) s, stato \(engine.state)")
        XCTAssertEqual(engine.state, .ready)
        XCTAssertTrue(layer.isReadyForDisplay)
        XCTAssertGreaterThan(reached, 0.5)
        engine.pause()
    }

    // MARK: Utilità

    private struct Pixel: CustomStringConvertible {
        var r, g, b: Int
        var description: String { "(\(r),\(g),\(b))" }
    }

    /// Salva il fotogramma e restituisce il colore nell'angolo in alto a sinistra.
    private func frame(_ generator: AVAssetImageGenerator, at seconds: Double, name: String) async throws -> Pixel {
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        try UIImage(cgImage: image).pngData()?.write(to: Self.output.appendingPathComponent("\(name).png"))
        var bytes = [UInt8](repeating: 0, count: 4)
        let corner = try XCTUnwrap(image.cropping(to: CGRect(x: 40, y: 40, width: 40, height: 40)))
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Pixel(r: Int(bytes[0]), g: Int(bytes[1]), b: Int(bytes[2]))
    }
}
