import Foundation

private func t(_ text: String, _ from: Int, _ to: Int, _ style: String, y: Double = 0, size: Double? = nil) -> EditModel.Title {
    .init(text: text, from: from, to: to, style: style, y: y, size: size)
}

extension EditModel {
    /// Raccolta pensata per dicembre 2026 e gennaio 2027. I testi sono solo un punto di partenza.
    public static let all: [EditModel] = [
        // MARK: Natale
        .init("n1", "Accendi l'albero", .christmas, "L'albero spento, poi acceso", bpm: 96, .festive, "4 4 2 2 4", look: "Mattino", .full, .zoomIn,
              cuts: [.flash, nil], air: .lights, airFrom: 1, titles: [t("Tre, due, uno", 0, 0, "Didascalia", y: 0.3), t("Buon Natale", 1, -1, "Editoriale", y: -0.28)], sounds: [1: .sparkle], free: true),
        .init("n2", "Prima e dopo il fiocco", .christmas, "Vestito di ogni giorno, poi quello della festa", bpm: 120, .pop, "4 1x4 4", look: "Pop", .full, .punch,
              cuts: [.whip, nil, nil, nil, nil], titles: [t("Ore 17", 0, 0, "Data", y: 0.3), t("Ore 20", 1, -1, "Colpo", y: 0.28)], sounds: [1: .whoosh]),
        .init("n3", "Sotto la carta regalo", .christmas, "Un pacco, poi ciò che contiene", bpm: 104, .festive, "4 2x4", look: "Limpido", .card(.tape, .wine), .still,
              titles: [t("Cosa c'è dentro?", 0, 0, "Mano", y: 0.4)], sounds: [1: .pop, 2: .pop, 3: .pop, 4: .pop], free: true),
        .init("n4", "Nevica in casa", .christmas, "Foto della giornata, una per battito", bpm: 104, .festive, "1x9 2x5", look: "Analogica", .grid(3, 3, .pine), .still,
              air: .snow, titles: [t("Natale 2026", 9, -1, "Editoriale", y: 0)]),
        .init("n5", "La lista dei desideri", .christmas, "Ciò che vorresti, un oggetto per scritta", bpm: 112, .pop, "4 1x6 2", look: "Limpido", .full, .punch,
              titles: [t("Cosa vuoi per Natale?", 0, 0, "Diretta", y: -0.25), t("Io:", 1, 1, "Diretta", y: -0.25)], sounds: [1: .click, 2: .click, 3: .click, 4: .click, 5: .click, 6: .click], free: true),
        .init("n6", "La tavola", .christmas, "Dal forno agli ospiti", bpm: 80, .warm, "3x6", look: "Pesca", .full, .alternate, cuts: [.dissolve],
              titles: [t("A tavola", 0, 1, "Editoriale", y: 0.3)], free: true),
        .init("n7", "Biglietto di auguri", .christmas, "Tre foto e una dedica", bpm: 72, .warm, "4x3 6", look: "Istantanea", .card(.polaroid, .cream), .still,
              air: .snow, titles: [t("Con affetto,\nda tutti noi", 3, -1, "Mano", y: -0.4)]),
        .init("n8", "La notte più lunga", .christmas, "Luci, finestre, strade vuote", bpm: 66, .dream, "4x5", look: "Notte americana", .full, .zoomOut, cuts: [.lumaMelt, .defocus],
              fx: [.glow: 0.35], air: .snow, titles: [t("24.12", 0, 1, "Cinema", size: 0.12)]),
        .init("n9", "Maglioni a confronto", .christmas, "Due foto per volta: chi vince?", bpm: 116, .pop, "2x8", look: "Pop", .split, .still,
              captions: "A|B|A|B|A|B|A|B", captionStyle: "Colpo", sounds: [0: .pop, 2: .pop, 4: .pop, 6: .pop]),
        .init("n10", "Il giorno dopo", .christmas, "Carta strappata, avanzi, divano", bpm: 76, .lounge, "3x6", look: "Nebbia", .full, .sway,
              titles: [t("26 dicembre", 0, 1, "Data", y: 0.3), t("Nessun programma", 3, -1, "Didascalia", y: 0.3)], free: true),

        // MARK: Capodanno
        .init("c1", "Dieci secondi", .newYear, "Dieci momenti e poi la festa", bpm: 120, .march, "2x10 8", look: "Metropoli", .full, .punch,
              fx: [.vignette: 0.4], air: .fireworks, airFrom: 10, titles: [t("2027", 10, -1, "Oro", y: -0.05, size: 0.3)],
              captions: "10|9|8|7|6|5|4|3|2|1", captionStyle: "Colpo", sounds: [8: .riser, 10: .impact]),
        .init("c2", "Mezzanotte in punto", .newYear, "La strada, il brindisi, i fuochi", bpm: 126, .midnight, "4 2 2 1x8 4", look: "Neon di notte", .full, .alternate, cuts: [nil, .flash],
              air: .confetti, airFrom: 3, titles: [t("23:59", 0, 2, "Codice", size: 0.16), t("00:00", 3, -1, "Colpo", y: -0.1, size: 0.3)], sounds: [2: .riser, 3: .impact]),
        .init("c3", "Dal 2026 al 2027", .newYear, "Ultima foto dell'anno, prima del nuovo", bpm: 100, .dream, "4 4 4 4", look: "Diapositiva", .full, .zoomIn, cuts: [.clock],
              air: .sparkles, airFrom: 2, titles: [t("2026", 0, 1, "Vuoto", size: 0.3), t("2027", 2, -1, "Locandina", size: 0.34)], sounds: [2: .whoosh], free: true),
        .init("c4", "Brindisi", .newYear, "Bicchieri che si toccano, volti che ridono", bpm: 124, .midnight, "2x4 1x8 4", look: "Estate 76", .full, .punch, cuts: [nil, nil, .lightLeak],
              fx: [.glow: 0.25], air: .confetti, airFrom: 4, titles: [t("Salute", 4, -1, "Locandina", y: 0.25)], sounds: [0: .ding]),
        .init("c5", "I buoni propositi", .newYear, "Una foto per ogni proposito", bpm: 96, .warm, "3x6", look: "Mattino", .card(.print, .cream), .still,
              titles: [t("Nel 2027", 0, 5, "Editoriale", y: -0.4)], captions: "Leggere di più|Chiamare chi manca|Partire una volta|Dormire otto ore|Imparare a cucinare|Dire qualche no", captionStyle: "Mano", free: true),
        .init("c6", "La prima alba", .newYear, "Il cielo del primo gennaio", bpm: 64, .dream, "6 6 6", look: "Pesca", .full, .zoomIn, cuts: [.lumaMelt],
              titles: [t("Giorno uno", 1, -1, "Cinema", y: 0.28, size: 0.075)], free: true),
        .init("c7", "Lascio, porto con me", .newYear, "Sopra ciò che lasci, sotto ciò che tieni", bpm: 92, .lounge, "4x6", look: "Analogica", .split, .still,
              captions: "Lascio|Porto con me|Lascio|Porto con me|Lascio|Porto con me", captionStyle: "Riquadro"),
        .init("c8", "Invito per la festa", .newYear, "Una foto della casa e tre dell'anno scorso", bpm: 122, .midnight, "4 2 2 4", look: "Neon di notte", .full, .zoomIn, cuts: [.glitch],
              titles: [t("31 dicembre\nore 21", 0, 0, "Neon"), t("Porta chi vuoi", 1, 2, "Neon"), t("Ti aspettiamo", 3, -1, "Neon")], sounds: [1: .glitch]),

        // MARK: Il 2026
        .init("r1", "Mi sembrava di non aver fatto niente", .recap, "Un momento qualunque, poi uno al mese", bpm: 128, .midnight, "8 1x12 4", look: "Analogica", .full, .punch,
              titles: [t("Mi sembra di non aver fatto\nniente quest'anno", 0, 0, "Didascalia", y: 0.28)],
              captions: "|gennaio|febbraio|marzo|aprile|maggio|giugno|luglio|agosto|settembre|ottobre|novembre|dicembre", captionStyle: "Data", sounds: [1: .impact]),
        .init("r2", "L'album che si sfoglia", .recap, "Foto e video di tutto l'anno", bpm: 100, .warm, "2x12 4", look: "Istantanea", .pile(.polaroid, .kraft), .still,
              titles: [t("Il nostro 2026", 0, 2, "Mano", y: -0.4)], sounds: [1: .shutter, 2: .shutter, 3: .shutter]),
        .init("r3", "Dodici mesi", .recap, "Una foto per mese", bpm: 108, .pop, "2x12", look: "Diapositiva", .card(.print, .night), .still,
              captions: "gennaio|febbraio|marzo|aprile|maggio|giugno|luglio|agosto|settembre|ottobre|novembre|dicembre", captionStyle: "Editoriale"),
        .init("r4", "Tutto in trenta foto", .recap, "Trenta foto velocissime", bpm: 140, .night, "0.5x30 4", look: "Pop", .full, .still,
              titles: [t("2026", 30, -1, "Locandina", size: 0.36)], sounds: [30: .impact], free: true),
        .init("r5", "I miei numeri", .recap, "Una foto per ogni numero dell'anno", bpm: 104, .pop, "3x5", look: "Metropoli", .full, .zoomIn, cuts: [.slideUp],
              fx: [.vignette: 0.5], captions: "2026 in numeri|12 viaggi|48 libri|1 trasloco|Mille grazie", captionStyle: "Locandina", sounds: [1: .pop, 2: .pop, 3: .pop, 4: .pop]),
        .init("r6", "Allora e adesso", .recap, "Una foto vecchia sopra, una di oggi sotto", bpm: 88, .dream, "4x4", look: nil, .split, .still,
              captions: "2016|2026|2016|2026", captionStyle: "Colpo", sounds: [1: .whoosh, 3: .whoosh], free: true),
        .init("r7", "Pellicola dell'anno", .recap, "Video brevi, anche mossi", bpm: 90, .lounge, "3x8", look: "Scaduta", .full, .sway, cuts: [.filmRoll, nil],
              fx: [.oldFilm: 0.45, .grain: 0.35], titles: [t("Bobina 2026", 0, 0, "Macchina", y: 0.3, size: 0.085)], sounds: [0: .rewind]),
        .init("r8", "Le persone del mio anno", .recap, "Un volto per clip", bpm: 74, .warm, "4x7", look: "Ritratto d'epoca", .full, .zoomIn, cuts: [.dissolve],
              titles: [t("Grazie a chi c'era", 0, 1, "Editoriale", y: 0.32, size: 0.085)], free: true),
        .init("r9", "Ultima pagina", .recap, "Le foto che chiudono l'anno", bpm: 70, .dream, "4x5 6", look: "Autunno", .pile(.tape, .cream), .still,
              titles: [t("Fine del capitolo", 5, -1, "Editoriale", y: 0.43, size: 0.085)]),

        // MARK: Coppia
        .init("p1", "Tu, a rallentatore", .couple, "Un solo sguardo e i momenti intorno", bpm: 68, .dream, "6 3 3 6", look: "Pesca", .full, .slow, cuts: [.defocus],
              fx: [.glow: 0.3], titles: [t("E poi sei arrivata tu", 0, 0, "Didascalia", y: 0.3)]),
        .init("p2", "Noi due in griglia", .couple, "Sei foto insieme", bpm: 100, .lounge, "1x6 6", look: "Lilla", .grid(2, 3, .white), .still,
              air: .hearts, airFrom: 6, titles: [t("Noi", 6, -1, "Editoriale", size: 0.2)], free: true),
        .init("p3", "Come ti vede chi ti ama", .couple, "Foto che hai fatto tu di nascosto", bpm: 84, .warm, "3x8", look: "Mattino", .card(.film, .black), .still,
              titles: [t("Come ti vedo io", 0, 2, "Mano", y: -0.41)]),
        .init("p4", "Ti ricordi?", .couple, "Dal primo giorno a oggi", bpm: 76, .dream, "4x6", look: "Istantanea", .full, .alternate, cuts: [.lightLeak],
              titles: [t("Ti ricordi?", 0, 0, "Messaggio", y: 0.1), t("Io sì", 5, -1, "Messaggio", y: 0.2)], sounds: [0: .typing]),

        // MARK: Famiglia
        .init("f1", "Quanto sei cresciuto", .family, "Una foto all'inizio dell'anno, una alla fine", bpm: 80, .warm, "4x6", look: "Latte", .split, .still,
              captions: "gennaio|dicembre|gennaio|dicembre|gennaio|dicembre", captionStyle: "Mano"),
        .init("f2", "I nonni raccontano", .family, "Video parlati, un ricordo per clip", bpm: 60, .warm, "8 8 8", look: "Analogica", .full, .zoomIn, cuts: [.dissolve],
              titles: [t("Raccontami di quando", 0, 0, "Editoriale", y: 0.3)], free: true),
        .init("f3", "Quattro zampe", .family, "Il tuo animale in ogni posa", bpm: 118, .pop, "1x8 4", look: "Pop", .full, .punch,
              titles: [t("Il vero padrone di casa", 0, 7, "Diretta", y: -0.3), t("Lui", 8, -1, "Fumetto", y: 0.25)], sounds: [0: .pop, 2: .pop, 4: .pop, 6: .pop, 8: .ding]),
        .init("f4", "Tanti auguri", .family, "Una foto per ogni anno importante", bpm: 112, .festive, "2x8 6", look: "Limpido", .pile(.polaroid, .white), .still,
              air: .confetti, airFrom: 8, titles: [t("Tanti auguri", 8, -1, "Locandina", y: -0.43, size: 0.13)]),

        // MARK: Viaggi
        .init("v1", "Tappa dopo tappa", .travel, "Un luogo per clip", bpm: 110, .pop, "3x7", look: "Mare", .full, .pan, cuts: [.whip],
              captions: "Partenza|Prima tappa|La strada|Il mare|La città|L'ultima sera|Casa", captionStyle: "Data", sounds: [1: .whoosh, 3: .whoosh, 5: .whoosh]),
        .init("v2", "Cartoline", .travel, "Paesaggi senza persone", bpm: 84, .lounge, "3x6", look: "Diapositiva", .card(.print, .kraft), .still,
              captions: "Un saluto da qui", captionStyle: "Mano", free: true),
        .init("v3", "Finestrino", .travel, "Riprese dal treno, dall'auto, dall'aereo", bpm: 72, .dream, "5x4", look: "Foglia e fuoco", .full, .slow, cuts: [.lumaMelt],
              titles: [t("Quasi arrivati", 0, 1, "Cinema", y: 0.32, size: 0.07)]),
        .init("v4", "Weekend in quindici secondi", .travel, "Dodici clip veloci", bpm: 128, .midnight, "2x4 1x8 4x4", look: "Estate 76", .full, .ramp, cuts: [nil, .zoomBlur, nil],
              titles: [t("48 ore", 0, 1, "Colpo", size: 0.28)], sounds: [4: .impact]),

        // MARK: Stile
        .init("s1", "Cambio sul battito", .style, "Un abito per clip, stessa inquadratura", bpm: 122, .night, "2x8", look: "Metropoli", .full, .punch, cuts: [nil, .flash],
              sounds: [0: .impact, 2: .shutter, 4: .shutter, 6: .shutter], free: true),
        .init("s2", "Scatto congelato", .style, "Ti muovi, poi resti in posa", bpm: 100, .night, "3 1 3 1 3 1", look: "Selenio", .full, .ramp, cuts: [.flash],
              sounds: [1: .shutter, 3: .shutter, 5: .shutter]),
        .init("s3", "Come mi vedo", .style, "Immagini che ti raccontano", bpm: 92, .dream, "1x6 5", look: "Scaduta", .grid(2, 3, .black), .still,
              titles: [t("Come mi vedo", 6, -1, "Editoriale")], sounds: [0: .click, 1: .click, 2: .click, 3: .click, 4: .click, 5: .click]),
        .init("s4", "In copertina", .style, "Un ritratto e cinque dettagli", bpm: 106, .lounge, "4 1x4 5", look: "Reportage", .full, .zoomIn,
              titles: [t("GENNAIO", 0, 0, "Locandina", y: -0.34, size: 0.24), t("Numero uno", 5, -1, "Editoriale", y: 0.32)], free: true),

        // MARK: Cucina
        .init("k1", "Ricetta in sei passi", .food, "Un passaggio per clip", bpm: 104, .lounge, "3x6 5", look: "Limpido", .full, .zoomIn, cuts: [.slide],
              captions: "Gli ingredienti|Si taglia|Si mescola|In forno|Si aspetta|Si impiatta|Buon appetito", captionStyle: "Riquadro", sounds: [6: .ding], free: true),
        .init("k2", "Il primo morso", .food, "Il piatto da vicino, al rallentatore", bpm: 70, .warm, "6 3 6", look: "Pesca", .full, .slow, cuts: [.defocus],
              titles: [t("Aspetta", 0, 0, "Didascalia", y: 0.32)]),

        // MARK: Lavoro
        .init("l1", "Dietro le quinte", .work, "Dal banco di lavoro al risultato", bpm: 108, .pop, "2x8 4", look: "Metropoli", .full, .alternate, cuts: [nil, nil, .strips],
              titles: [t("Ciò che non si vede", 0, 2, "Riquadro", y: 0.3), t("Ciò che si vede", 8, -1, "Locandina", y: 0.26)], free: true),
        .init("l2", "Prodotto in primo piano", .work, "Cinque dettagli e il prodotto intero", bpm: 112, .night, "2x5 6", look: "Limpido", .full, .zoomIn, cuts: [.zoomBlur],
              titles: [t("Nome del prodotto", 5, -1, "Locandina", y: -0.3), t("Prezzo e dove trovarlo", 5, -1, "Riquadro", y: 0.32)], sounds: [5: .impact]),
        .init("l3", "Un anno di lavori", .work, "Prima sopra, dopo sotto", bpm: 96, .lounge, "3x8", look: nil, .split, .still,
              captions: "Prima|Dopo|Prima|Dopo|Prima|Dopo|Prima|Dopo", captionStyle: "Diretta"),

        // MARK: Musica e sport
        .init("m1", "Ogni colpo un taglio", .music, "Azioni brevi e decise", bpm: 140, .night, "2 1x6 0.5x8 4", look: "Thriller", .full, .punch,
              fx: [.sharpen: 0.3], sounds: [0: .impact, 15: .impact]),
        .init("m2", "Serie dopo serie", .music, "Allenamento, una clip per esercizio", bpm: 132, .march, "2x8 4", look: "Reportage", .full, .ramp,
              titles: [t("Nessuno guarda", 0, 3, "Colpo", y: 0.28), t("Fallo lo stesso", 4, -1, "Colpo", y: 0.28)], sounds: [0: .heartbeat, 4: .impact], free: true),

        // MARK: Inverno
        .init("w1", "Fuori nevica", .winter, "Finestra, tazza, coperta", bpm: 70, .warm, "4x5", look: "Nebbia", .full, .zoomIn, cuts: [.dissolve],
              air: .snow, titles: [t("Resto a casa", 0, 1, "Mano", y: 0.3, size: 0.14)], free: true),
        .init("w2", "Pista nera", .winter, "Discese, cadute, rifugio", bpm: 136, .midnight, "2x4 1x6 4", look: "Mare", .full, .ramp, cuts: [nil, .whip],
              air: .snow, titles: [t("Ultima discesa", 0, 1, "Locandina", y: 0.25)], sounds: [0: .whoosh, 4: .impact]),
    ]
}
