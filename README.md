# VideoEditorKit

Codice iniziale per un editor video iOS: 4 moduli, nessuna dipendenza esterna.

| Cartella | Contenuto |
| --- | --- |
| `Sources/EditorCore` | Modello dati, keyframe, taglio, transizioni, piano di rendering, salvataggio. Solo Foundation |
| `Sources/RenderEngine` | `AVMutableComposition`, compositor personalizzato, renderer e shader Metal, player, export |
| `Sources/EditorFeature` | Stato dell'editor, timeline interattiva, schermata completa |
| `App` | App completa: progetto Xcode, importazione da Foto, video di prova, test nel simulatore |
| `Tests/EditorCoreTests` | 23 test, incluse 4.000 modifiche casuali |

## Avvio

Servono un Mac con Xcode 26 o successivo (Xcode 26.3 richiede macOS 15.6, Xcode 27 richiede macOS 26.6) e,
per provare davvero, un iPhone con iOS 26 o successivo.

Prima di tutto installa il componente che compila gli shader: Xcode > Settings > Components > Metal Toolchain,
oppure `xcodebuild -downloadComponent MetalToolchain` nel Terminale.

Per compilare solo la libreria, senza creare un'app, dalla cartella del pacchetto:

    xcodebuild -scheme VideoEditorKit -destination 'generic/platform=iOS Simulator' build 2>&1 | tee build.log

1. Apri `App/Ediph.xcodeproj`: il progetto è già collegato alla libreria.
2. Per l'iPhone, in Signing & Capabilities del target Ediph scegli il tuo Team.
3. Cmd+R avvia l'app, Cmd+U esegue le prove. Con `+` importi i video.
   Con l'argomento di avvio `-demo` si apre un montaggio già pronto.

## Stato delle verifiche

- **Nel simulatore iOS 26.5 e iOS 27.2** (Xcode 26 e 27.1): app compilata; composizione, colori, orientamento,
  anteprima ed export HEVC verificati dai test. Su iOS 27 resta da confermare la prova dei tocchi.
- **EditorCore**: 23 test superati su Linux con Swift 6.0.2.
- **Da provare su un iPhone vero**: fluidità, video 4K e HDR, consumo, importazione da Foto.
- RenderEngine ed EditorFeature usano la modalità linguaggio Swift 5: il passaggio a Swift 6 è ancora da fare.

## iOS 27

Sul forum Apple (https://developer.apple.com/forums/thread/837179) è segnalato che un `AVPlayerItem` con compositor
personalizzato fallisce con `-11800 / -12784`. Nelle prove di questo pacchetto, sul simulatore iOS 27.2, il codice
`-12784` compare nel registro ma anteprima ed export funzionano. Resta da verificare su un iPhone con iOS 27.

Se lì fallisse: togliere `videoComposition` dall'`AVPlayerItem`, che resta come orologio e audio, e leggere i
fotogrammi con `AVAssetReaderVideoCompositionOutput` verso `AVSampleBufferDisplayLayer`.
Compositor, renderer e shader restano identici.

## Non ancora presenti

Disegno di testo, sticker e immagini (il modello li prevede, il renderer li salta), miniature e forme d'onda,
HDR, LUT, maschere, optical flow, sottotitoli, ducking. Un progetto che termina con solo testo, senza video o
audio sotto, richiederà un video vuoto di riempimento.

## Senza un Mac: GitHub Actions

`.github/workflows/build.yml` compila l'app a ogni caricamento, la prova nei simulatori iOS 26 e iOS 27 e
conserva schermate, fotogrammi e video esportato nella scheda Actions, sezione Artifacts.
