# Ediph

Editor video per iPhone. Progetto Xcode in `App/Ediph.xcodeproj`, librerie in `Sources`, nessuna dipendenza esterna.

| Cartella | Contenuto |
| --- | --- |
| `Sources/EditorCore` | Modello, montaggio, keyframe, testi, curve, LUT, battiti, ducking, sottotitoli, archivio. Solo Foundation |
| `Sources/RenderEngine` | Composizione, renderer e shader Metal, testi, maschere, miniature, forme d'onda, trascrizione, export |
| `Sources/EditorFeature` | Progetti, timeline, anteprima con gesture, pannelli, esportazione |
| `App` | App, video di prova, test nel simulatore |
| `Tests/EditorCoreTests` | Test del nucleo |

## Funzioni

- **Progetti:** elenco, copia, nome, eliminazione, salvataggio automatico con copia di riserva.
- **Montaggio:** taglio, trim, riordino, sovrapposizioni, tagli a J e a L, transizioni, rampe di velocità con curva.
- **Livelli:** video, foto, testi, sticker, regolazioni; posizione, scala e rotazione con le dita; keyframe.
- **Colore:** regolazioni base, ruote, curve RGB, HSL a sei fasce, LUT `.cube` in ingresso e in uscita.
- **Transizioni:** 36, in sei gruppi.
- **Effetti:** 25 regolabili e animabili, un colore solo, telo verde, maschere, rimozione dello sfondo;
  qualunque effetto può pulsare sui battiti della musica.
- **Audio:** musica, voce fuori campo, dissolvenze, ducking, battiti con aggancio, montaggio a tempo,
  riduzione del rumore, cinque effetti vocali, equalizzatore a sei bande.
- **Sincronia:** spostamento del suono al millesimo di secondo, allineamento automatico tra video e brano,
  adattamento della durata, velocità di brevi tratti.
- **Caratteri:** 26 inclusi con licenza aperta, quelli del telefono, importazione di .ttf e .otf, riconoscimento da una foto.
- **Volti:** 12 accessori che seguono posizione, distanza e inclinazione del viso, su una o più persone.
- **Sticker:** emoji, segni di enfasi che si disegnano da soli, ritagli da foto e video, immagini create con Apple Intelligence.
- **Scene animate:** da una foto, soggetto e sfondo su piani separati (profondità, titolo dietro, entrata, eco, copertina), senza servizi esterni.
- **Karaoke:** voce tolta o abbassata, testo a tempo da file `.lrc` o battuto a mano.
- **Automatismi:** inquadratura che segue il soggetto, testi e sticker che inseguono ciò che hanno sotto.
- **Rallentatore fluido:** fotogrammi generati nei tratti lenti, in un file a parte; tagli e audio non cambiano.
- **Anteprima leggera:** copie ridotte dei video 4K durante il montaggio; l'export legge gli originali.
- **Tracce:** silenzio, visibilità, blocco e ordine dei livelli.
- **Testo:** 15 stili, 18 animazioni, alone, rilievo, sfumatura, evidenziatore; testo dietro la persona; lettura ad alta voce, anche di tutti i testi insieme.
- **Sottotitoli:** automatici, con parola evidenziata, correzione in blocco, vocabolario personale, file `.srt`.
- **Parlato:** pause tolte in blocco con anteprima del risparmio; clip brevi ricavate da video lunghi.
- **Intonazione:** nota cantata scritta nel video, intonatore dal vivo.
- **Immagine:** stabilizzazione a tre intensità, fermo immagine, ritocco della pelle, aumento della risoluzione,
  volti nascosti e seguiti, undici metodi di fusione.
- **Filtri e colore assistito:** 26 filtri, correzione automatica, colori copiati da una foto o dalla clip precedente.
- **Montaggio dal testo:** si cancellano parole dalla trascrizione e spariscono dal video; ricerca delle esitazioni e delle frasi ripetute.
- **Modelli:** 52 originali in 11 categorie, a tempo, con scritte modificabili; ogni progetto si condivide come file `.ediph` o codice QR, senza foto, video né musica.
- **Suoni originali:** 8 basi ritmiche e 12 effetti calcolati sul telefono, senza diritti di terzi.
- **Atmosfera:** neve, coriandoli, fuochi, scintille, cuori, luci, petali, braci; carte e fondi da album.
- **Fuori dall'editor:** Home, progetti con cartelle e cestino, strumenti rapidi, Taccuino con lista delle riprese, profilo, impostazioni, sei schemi colore.
- **Interfaccia:** anteprima al centro, quattro cassetti laterali con riquadri disegnati dal motore sul contenuto dell'utente, barra che cambia con la selezione, modelli in movimento da sfogliare a tutto schermo; due dita annullano, tre ripristinano.
- **Bozze:** salvataggio continuo, ripresa dal punto lasciato, versioni con nome.
- **Pagina personale:** sito pronto da pubblicare, creato sul telefono.
- **Esportazione:** 720p, 1080p, 4K; 24, 30, 60 fps; HEVC, H.264, ProRes; bitrate a scelta; AAC, Apple Lossless, PCM;
  solo audio in m4a o wav; salvataggio in Foto, in File e sui cloud collegati.

## Avvio

Mac con Xcode 26 o successivo (Xcode 27 richiede macOS 26.6) e iPhone con iOS 26 o successivo.

1. Installa il compilatore degli shader: Xcode > Settings > Components > Metal Toolchain.
2. Apri `App/Ediph.xcodeproj`, scegli il tuo Team in Signing & Capabilities, premi Cmd+R.
3. Cmd+U esegue le prove. L'argomento `-demo` apre un montaggio già pronto.

`App/project.yml` è la sorgente del progetto Xcode (XcodeGen): serve solo per rigenerarlo.

## Versione base e Pro

- `Sources/EditorCore/Plans.swift` decide cosa è gratuito (`BasePlan`) e riconosce le funzioni Pro di un progetto.
- `ProStore` legge l'abbonamento da StoreKit a ogni avvio: nessun server, nessun segno «Pro» salvato sul telefono.
- Un progetto con funzioni Pro si apre e si modifica sempre; Pro serve per aggiungerne e per esportare.
- La firma «Fatto con Ediph» si aggiunge solo al video esportato e si toglie gratis dalla schermata Esporta.

Nelle versioni di prova (Debug) Pro è sbloccato. Per provare la base: corona nell'elenco progetti > interruttore
in basso, oppure argomento di avvio `-base`. Avviando da Xcode gli acquisti sono finti (`App/Ediph.storekit`,
prezzi di esempio).

Prima della pubblicazione, in App Store Connect (serve l'iscrizione ad Apple Developer):

1. Accetta il contratto per le app a pagamento e inserisci dati fiscali e bancari.
2. Crea un gruppo di abbonamenti «Ediph Pro» con `ai.pinemo.ediph.pro.annuale` (1 anno) e
   `ai.pinemo.ediph.pro.mensile` (1 mese), senza condivisione in famiglia.
3. A ciascuno aggiungi un'offerta introduttiva: gratis, 1 settimana.
4. Inserisci l'indirizzo dell'informativa sulla privacy e le condizioni d'uso: la schermata Pro li mostra da sola.

## Pubblicità (predisposta, spenta)

- `AdPolicy` (nucleo, con test) decide dove e quando. A tutto schermo: chiudendo un'esportazione riuscita o tornando
  all'elenco dopo almeno 90 secondi di lavoro, con almeno 3 minuti tra uno e l'altro. Mai con Pro, mai mentre si monta,
  mai prima del primo video finito.
- Un video guardato per scelta sblocca **una** funzione Pro in **un** progetto: gli strumenti per 24 ore, le opzioni di
  esportazione (4K, ProRes, bitrate, formati audio) per un solo file. Al massimo 6 al giorno.
- `AdProvider` è il solo punto di contatto con una rete. Finché nessuno chiama `AdCenter.shared.start(_:)` non c'è
  alcun SDK, nessuna richiesta di rete e nessun annuncio.
- Per attivarla: aggiungere l'SDK al solo progetto `App`, scrivere un `AdProvider`, avviarlo dopo il consenso.

## Prove su GitHub

Tre workflow, **solo a mano** dalla scheda Actions (Run workflow). I caricamenti non avviano nulla.

- **Solo compilazione:** per iPhone, senza simulatore. È il controllo più rapido.
- **Compila e prova:** test nei simulatori iOS 26 e iOS 27.
- **Fotografa le schermate:** apre l'app e salva un'immagine di ogni pannello, da scaricare in fondo alla pagina (Artifacts).

Rallentatore fluido e aumento della risoluzione non esistono nel simulatore: si compilano solo con il primo
workflow e si provano solo su un iPhone.
Se la compilazione fallisce, gli errori sono in fondo alla pagina della prova, alla voce Annotations.

## Prove su Codemagic

Alternativa quando i Mac di GitHub sono occupati. `codemagic.yaml` definisce due flussi, solo a mano:
**Compila l'app** e **Compila e prova nel simulatore**.

## Stato delle verifiche

- **Nucleo:** compilato ed eseguito con Swift 6.0.2, tutti i test superati.
- **Shader:** transizioni ed effetti eseguiti su CPU con immagini di prova.
- **Motore e interfaccia:** tipi controllati contro dichiarazioni sostitutive ricavate dalla documentazione Apple.
  La versione del 25 dicembre 2026 funzionava nei simulatori iOS 26.5 e 27.2; quella caricata il 26 dicembre alle 12:41
  è stata compilata con Xcode. **Le funzioni aggiunte dopo non sono ancora state compilate con successo**.
- **Mai provati:** iPhone reale, video 4K, sottotitoli, rimozione dello sfondo, microfono, effetti vocali,
  inseguimento del soggetto, karaoke, stabilizzazione, lettura ad alta voce, intonatore, aspetto dei nuovi testi, allineamento su brani reali, export personalizzato, salvataggio in Foto.

## Non ancora presenti

Sincronizzazione iCloud dei progetti, traduzione dei sottotitoli, HDR e Log,
libreria di effetti sonori, versione iPad. L'export in MP3 non è previsto: iOS non offre un codificatore MP3.
