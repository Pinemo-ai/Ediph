# VideoEditorKit

Codice iniziale per un editor video iOS: 4 moduli, nessuna dipendenza esterna.

| Cartella | Contenuto |
| --- | --- |
| `Sources/EditorCore` | Modello dati, keyframe, taglio, transizioni, piano di rendering, salvataggio. Solo Foundation |
| `Sources/RenderEngine` | `AVMutableComposition`, compositor personalizzato, renderer e shader Metal, player, export |
| `Sources/EditorFeature` | Stato dell'editor, timeline interattiva, schermata completa |
| `App/VideoEditorApp.swift` | Punto di ingresso di esempio, con importazione da Foto |
| `Tests/EditorCoreTests` | 23 test, incluse 4.000 modifiche casuali |

## Avvio

Servono un Mac con Xcode 26 o successivo (Xcode 26.3 richiede macOS 15.6, Xcode 27 richiede macOS 26.6) e,
per provare davvero, un iPhone con iOS 26 o successivo.

Prima di tutto installa il componente che compila gli shader: Xcode > Settings > Components > Metal Toolchain,
oppure `xcodebuild -downloadComponent MetalToolchain` nel Terminale.

Per compilare solo la libreria, senza creare un'app, dalla cartella del pacchetto:

    xcodebuild -scheme VideoEditorKit -destination 'generic/platform=iOS Simulator' build 2>&1 | tee build.log

1. In Xcode: File > New > Project > iOS > App. Nome a piacere, interfaccia SwiftUI, minimo iOS 26.
2. File > Add Package Dependencies > Add Local, scegli la cartella `VideoEditorKit` e aggiungi la libreria
   `VideoEditorKit` al target dell'app.
3. Elimina i file `...App.swift` e `ContentView.swift` creati da Xcode e aggiungi `App/VideoEditorApp.swift` al target.
4. Avvia su un iPhone. Con `+` importi i video. Per i test apri direttamente `Package.swift` in Xcode e premi Cmd+U.

## Stato delle verifiche

- **EditorCore**: compilato con Swift 6.0.2, tutti i test superati.
- **Shader delle transizioni**: il sorgente è stato eseguito su CPU; a 0% e 100% l'immagine coincide con l'originale.
- **RenderEngine ed EditorFeature**: tipi controllati contro dichiarazioni sostitutive scritte a mano dalla
  documentazione Apple. **Non sono mai stati compilati con Xcode né eseguiti su un dispositivo**: alla prima
  compilazione aspettati qualche correzione. `App/` ha superato solo il controllo sintattico.
- Per questo i due moduli usano la modalità linguaggio Swift 5: le differenze di concorrenza
  con l'SDK reale danno avvisi, non errori. Passare a Swift 6 dopo la prima compilazione pulita.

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

`.github/workflows/build.yml` compila la libreria su un Mac di GitHub a ogni caricamento. Il contenuto di questa
cartella (non la cartella stessa) va nella radice del repository. Il log si scarica dalla scheda Actions, voce `build-log`.
