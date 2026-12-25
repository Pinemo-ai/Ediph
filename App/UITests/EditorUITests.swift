import XCTest

/// Usa l'app come farebbe una persona e salva una schermata a ogni passo.
@MainActor
final class EditorUITests: XCTestCase {
    private func shot(_ name: String) {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Risultati", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }

    func testWalkthrough() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()

        let play = app.buttons["Riproduci o metti in pausa"]
        XCTAssertTrue(play.waitForExistence(timeout: 60))
        sleep(5)
        shot("schermata-1-apertura")

        // La timeline occupa 260 punti sopra la barra degli strumenti (64) e il margine inferiore.
        let split = app.buttons["Dividi"]
        XCTAssertTrue(split.exists)
        let height = app.frame.height, width = app.frame.width
        let bottom = split.exists ? split.frame.midY - 32 : height - 98
        func point(_ x: CGFloat, _ yInTimeline: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: bottom - 260 + yInTimeline))
        }

        // Scrubbing: il contenuto scorre verso sinistra, il tempo avanza.
        point(width * 0.8, 160).press(forDuration: 0.02, thenDragTo: point(width * 0.2, 160))
        sleep(2)
        shot("schermata-2-scrubbing")

        play.tap()
        sleep(2)
        shot("schermata-3-riproduzione")
        play.tap()
        sleep(1)

        // Selezione: la clip principale è la prima riga, sotto il righello.
        point(width * 0.5 - 30, 24 + 32).tap()
        sleep(1)
        shot("schermata-4-selezione")

        if app.buttons["Colore"].waitForExistence(timeout: 3) {
            app.buttons["Colore"].tap()
            sleep(1)
            let slider = app.sliders.element(boundBy: 0)
            if slider.waitForExistence(timeout: 3) { slider.adjust(toNormalizedSliderPosition: 0.8) }
            sleep(1)
            shot("schermata-5-colore")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: -255))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
            sleep(1)
        } else {
            XCTFail("La clip non risulta selezionata")
        }

        if split.isHittable { split.tap() }
        sleep(2)
        shot("schermata-6-taglio")
        XCTAssertTrue(app.buttons["Annulla"].isEnabled)
    }
}
