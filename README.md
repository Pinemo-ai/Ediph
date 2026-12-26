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
- **Karaoke:** voce tolta o abbassata, testo a tempo da file `.lrc` o battuto a mano.
- **Automatismi:** inquadratura che segue il soggetto, testi e sticker che inseguono ciò che hanno sotto.
- **Rallentatore fluido:** fotogrammi generati nei tratti lenti, in un file a parte; tagli e audio non cambiano.
- **Anteprima leggera:** copie ridotte dei video 4K durante il montaggio; l'export legge gli originali.
- **Tracce:** silenzio, visibilità, blocco e ordine dei livelli.
- **Testo:** 15 stili, 18 animazioni, alone, rilievo, sfumatura, evidenziatore; testo dietro la persona; lettura ad alta voce.
- **Sottotitoli:** automatici, con parola evidenziata, correzione in blocco, vocabolario personale, file `.srt`.
- **Parlato:** pause tolte in blocco con anteprima del risparmio; clip brevi ricavate da video lunghi.
- **Intonazione:** nota cantata scritta nel video, intonatore dal vivo.
- **Immagine:** stabilizzazione a tre intensità, fermo immagine, ritocco della pelle, aumento della risoluzione,
  volti nascosti e seguiti, undici metodi di fusione.
- **Filtri e colore assistito:** 26 filtri, correzione automatica, colori copiati da una foto o dalla clip precedente.
- **Montaggio dal testo:** si cancellano parole dalla trascrizione e spariscono dal video; ricerca delle esitazioni.
- **Modelli:** ogni progetto si riusa con altri video, a tempo con la stessa musica.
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

## Prove su GitHub

Due workflow, **solo a mano** dalla scheda Actions (Run workflow). I caricamenti non avviano nulla.

- **Solo compilazione:** per iPhone, senza simulatore. È il controllo più rapido.
- **Compila e prova:** test nei simulatori iOS 26 e iOS 27.

Rallentatore fluido e aumento della risoluzione non esistono nel simulatore: si compilano solo con il primo
workflow e si provano solo su un iPhone.

## Prove su Codemagic

Alternativa quando i Mac di GitHub sono occupati. `codemagic.yaml` definisce due flussi, solo a mano:
**Compila l'app** e **Compila e prova nel simulatore**.

## Stato delle verifiche

- **Nucleo:** compilato ed eseguito con Swift 6.0.2, tutti i test superati.
- **Shader:** transizioni ed effetti eseguiti su CPU con immagini di prova.
- **Motore e interfaccia:** tipi controllati contro dichiarazioni sostitutive ricavate dalla documentazione Apple.
  La versione del 25 dicembre 2026 funzionava nei simulatori iOS 26.5 e 27.2; quella caricata il 26 dicembre alle 9:57
  è stata compilata con Xcode. **Le funzioni aggiunte dopo non sono ancora state compilate**.
- **Mai provati:** iPhone reale, video 4K, sottotitoli, rimozione dello sfondo, microfono, effetti vocali,
  inseguimento del soggetto, karaoke, stabilizzazione, lettura ad alta voce, intonatore, aspetto dei nuovi testi, allineamento su brani reali, export personalizzato, salvataggio in Foto.

## Non ancora presenti

Versione base e Pro, sincronizzazione iCloud dei progetti, traduzione dei sottotitoli, HDR e Log,
libreria di effetti sonori, versione iPad. L'export in MP3 non è previsto: iOS non offre un codificatore MP3.
