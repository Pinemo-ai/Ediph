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

        // La timeline comincia subito sotto la riga di riproduzione, alta 48. Con testo e video è alta 24 + 116 + 8 punti.
        let bottom = play.frame.midY + 24 + 148, width = app.frame.width
        func point(_ x: CGFloat, _ yInTimeline: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: bottom - 148 + yInTimeline))
        }
        /// Trascina piano e si ferma prima di staccare il dito: niente inerzia.
        func scrub(from a: CGFloat, to b: CGFloat) {
            point(width * a, 60).press(forDuration: 0.05, thenDragTo: point(width * b, 60),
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

        // Selezione: la clip principale è la seconda riga, sotto il testo.
        point(width * 0.5 - 30, 24 + 46 + 32).tap()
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
            app.buttons["Fatto"].tap()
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

    /// Album di tutte le schermate, per vedere menù e pannelli senza un iPhone.
    /// Non controlla nulla: se un pannello non si apre passa al successivo e lo annota.
    func testAlbum() throws {
        continueAfterFailure = true
        app.launchArguments = ["-demo"]
        app.launch()
        let split = app.buttons["Dividi"]
        XCTAssertTrue(split.waitForExistence(timeout: 60))
        sleep(4)

        var number = 0
        func photo(_ name: String) {
            number += 1
            shot(String(format: "album-%02d-", number) + name)
        }
        func panel(_ title: String, chips: [String] = [], scrolls: Int = 1) {
            let button = app.buttons[title]
            guard button.waitForExistence(timeout: 5) else { note("\(title): pulsante assente"); return }
            button.tap()
            let done = app.buttons["Fatto"]
            guard done.waitForExistence(timeout: 8) else { note("\(title): il pannello non si apre"); return }
            sleep(1)
            photo(title)
            for chip in chips where app.buttons[chip].exists {
                app.buttons[chip].tap()
                sleep(1)
                photo("\(title)-\(chip)")
            }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.93)), to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            for _ in 0..<scrolls {
                from.press(forDuration: 0.05, thenDragTo: to)
                sleep(1)
                photo("\(title)-sotto")
            }
            done.tap()
            _ = wait(5) { !done.exists }
        }

        photo("Editor")
        for title in ["Sottotitoli", "Intonazione", "Clip brevi", "Trascrizione", "Formato", "Tracce"] { panel(title) }
        panel("Sticker", chips: ["Enfasi", "I miei"], scrolls: 0)
        for (name, tabs) in [("Montaggio", ["Passaggi", "Velocità"]), ("Immagine", ["Effetti", "Regola"]), ("Testo e grafica", ["Atmosfera"]), ("Audio", ["Suoni"])] {
            let grip = app.buttons["Cassetto \(name)"]
            guard grip.exists else { note("cassetto \(name): presa assente"); continue }
            grip.tap()
            sleep(3)
            photo("Cassetto-\(name)")
            for tab in tabs where app.buttons[tab].exists {
                app.buttons[tab].firstMatch.tap()
                sleep(3)
                photo("Cassetto-\(name)-\(tab)")
            }
            app.buttons["Chiudi il cassetto"].tap()
            sleep(1)
        }

        // La clip principale è la seconda riga della timeline, sotto il testo.
        let y = app.buttons["Riproduci o metti in pausa"].frame.midY + 24 + 24 + 46 + 32
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.5 + 40, dy: y)).tap()
        if app.buttons["Colore"].waitForExistence(timeout: 8) {
            photo("Clip selezionata")
            panel("Velocità")
            panel("Audio", scrolls: 2)
            panel("Colore", chips: ["Base", "Ruote", "Curve", "HSL", "LUT"], scrolls: 0)
            panel("Effetti")
            for title in ["Maschera", "Stabilizza", "Migliora"] { panel(title) }
        } else { note("clip non selezionata") }

        if app.buttons["Versioni"].exists {
            app.buttons["Versioni"].tap()
            sleep(2)
            photo("Versioni")
            app.buttons["Chiudi"].tap()
            sleep(1)
        }
        if app.buttons["Esporta"].exists {
            app.buttons["Esporta"].tap()
            sleep(2)
            photo("Esporta")
            app.swipeUp()
            sleep(1)
            photo("Esporta-sotto")
            app.buttons["Chiudi"].tap()
            sleep(1)
        }
        app.buttons["Progetti"].tap()
        sleep(2)
        photo("Progetti")
        for section in ["Progetti", "Modelli", "Strumenti", "Home"] where app.buttons[section].exists {
            app.buttons[section].firstMatch.tap()
            sleep(2)
            photo("Sezione-\(section)")
        }
        if app.buttons["Profilo"].exists {
            app.buttons["Profilo"].tap()
            sleep(2)
            photo("Profilo")
            if app.buttons["Impostazioni"].exists { app.buttons["Impostazioni"].tap(); sleep(2); photo("Impostazioni") }
        }
    }
}
