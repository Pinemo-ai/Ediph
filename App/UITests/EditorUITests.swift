import XCTest

/// Usa l'app come farebbe una persona e salva una schermata a ogni passo.
/// Ogni attesa dipende da ciò che l'app mostra, non dalla velocità del Mac.
@MainActor
final class EditorUITests: XCTestCase {
    private let app = XCUIApplication()

    private static let output: URL = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Risultati", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: Self.output.appendingPathComponent("\(name).png"))
    }

    private func note(_ text: String) {
        let url = Self.output.appendingPathComponent("esito.txt")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + "tocchi: \(text)\n").write(to: url, atomically: true, encoding: .utf8)
        print("ESITO: \(text)")
    }

    /// Tempo mostrato dall'app, in secondi (formato MM:SS:FF a 30 fps).
    private var time: Double {
        let parts = app.staticTexts["timecode"].label.split(separator: ":").compactMap { Double($0) }
        return parts.count == 3 ? parts[0] * 60 + parts[1] + parts[2] / 30 : -1
    }

    private func wait(_ seconds: Double = 15, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    func testWalkthrough() throws {
        continueAfterFailure = true
        app.launchArguments = ["-demo"]
        app.launch()

        let play = app.buttons["Riproduci o metti in pausa"]
        let split = app.buttons["Dividi"]
        XCTAssertTrue(play.waitForExistence(timeout: 60))
        XCTAssertTrue(split.waitForExistence(timeout: 10))
        sleep(5)
        shot("schermata-1-apertura")

        // La timeline occupa 260 punti sopra la barra degli strumenti, alta 64.
        let bottom = split.frame.midY - 32, width = app.frame.width
        func point(_ x: CGFloat, _ yInTimeline: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: bottom - 260 + yInTimeline))
        }
        /// Trascina piano e si ferma prima di staccare il dito: niente inerzia.
        func scrub(from a: CGFloat, to b: CGFloat) {
            point(width * a, 160).press(forDuration: 0.05, thenDragTo: point(width * b, 160),
                                        withVelocity: .slow, thenHoldForDuration: 0.5)
            sleep(1)
        }

        // Riproduzione: parte, il tempo avanza, si ferma.
        play.tap()
        XCTAssertTrue(wait { self.time > 0.6 }, "il tempo non avanza")
        shot("schermata-2-riproduzione")
        if play.value as? String == "in riproduzione" { play.tap() }
        XCTAssertTrue(wait { play.value as? String == "in pausa" }, "la pausa non risponde")
        note("riproduzione ferma a \(String(format: "%.2f", time)) s")

        // Scrubbing: prima all'inizio, poi circa 2 secondi avanti (80 punti al secondo).
        for _ in 0..<4 where time > 0.05 { scrub(from: 0.15, to: 0.85) }
        XCTAssertLessThan(time, 0.1, "non si torna all'inizio")
        scrub(from: 0.7, to: 0.3)
        let position = time
        note("dopo lo scrubbing \(String(format: "%.2f", position)) s, attesi circa \(String(format: "%.2f", Double(width) * 0.4 / 80))")
        XCTAssertGreaterThan(position, 0.8, "lo scrubbing non muove il tempo")
        shot("schermata-3-scrubbing")

        // Selezione: la clip principale è la prima riga, sotto il righello.
        point(width * 0.5 - 30, 24 + 32).tap()
        let color = app.buttons["Colore"]
        let selected = color.waitForExistence(timeout: 10)
        shot("schermata-4-selezione")
        note("selezione \(selected ? "riuscita" : "NON riuscita")")
        XCTAssertTrue(selected, "la clip non risulta selezionata")

        if selected {
            color.tap()
            let slider = app.sliders.element(boundBy: 0)
            XCTAssertTrue(slider.waitForExistence(timeout: 10))
            slider.adjust(toNormalizedSliderPosition: 0.8)
            sleep(2)
            shot("schermata-5-colore")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: -255))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
            XCTAssertTrue(wait { !slider.exists }, "il pannello colore non si chiude")
        }

        let undo = app.buttons["Annulla"]
        split.tap()
        let done = wait { undo.isEnabled }
        shot("schermata-6-taglio")
        let alert = app.alerts.firstMatch
        note("taglio \(done ? "riuscito" : "NON riuscito")" + (alert.exists ? ", avviso: \(alert.staticTexts.allElementsBoundByIndex.map(\.label))" : ""))
        XCTAssertTrue(done, "il taglio non risulta nella cronologia")
    }
}
