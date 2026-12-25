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

- **Libreria completa** (EditorCore, RenderEngine, EditorFeature): compilata con Xcode 26 per il simulatore iOS.
- **EditorCore**: 23 test superati su Linux con Swift 6.0.2.
- **Shader delle transizioni**: il sorgente è stato eseguito su CPU; a 0% e 100% l'immagine coincide con l'originale.
- **Da provare**: anteprima, gesture ed export non sono mai stati eseguiti. `App/` non è ancora stata compilata.
- RenderEngine ed EditorFeature usano la modalità linguaggio Swift 5: il passaggio a Swift 6 è ancora da fare.

## iOS 27

Sul forum Apple (https://developer.apple.com/forums/thread/837179) è segnalato che, compilando con Xcode 27,
un `AVPlayerItem` con compositor personalizzato fallisce con `-11800 / -12784`. Un altro progetto lo ha misurato
sul simulatore iOS 27, dove invece export e `AVAssetReader` funzionano
(https://github.com/arnaudmaillet/core-platform-ios/pull/170). Il comportamento sui dispositivi non è documentato.

- Primo controllo: iPhone fisico, oppure simulatore iOS 26.5.
- Se fallisce anche lì: togliere `videoComposition` dall'`AVPlayerItem`, che resta come orologio e audio, e
  leggere i fotogrammi con `AVAssetReaderVideoCompositionOutput` verso `AVSampleBufferDisplayLayer`.
  Compositor, renderer e shader restano identici.

## Non ancora presenti

Disegno di testo, sticker e immagini (il modello li prevede, il renderer li salta), miniature e forme d'onda,
HDR, LUT, maschere, optical flow, sottotitoli, ducking. Un progetto che termina con solo testo, senza video o
audio sotto, richiederà un video vuoto di riempimento.

## Senza un Mac: GitHub Actions

`.github/workflows/build.yml` compila l'app a ogni caricamento, la prova nei simulatori iOS 26 e iOS 27 e
conserva schermate, fotogrammi e video esportato nella scheda Actions, sezione Artifacts.
