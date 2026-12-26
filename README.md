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
- **Effetti:** sfocatura, nitidezza, vignettatura, grana, separazione RGB, pixel, maschere, rimozione dello sfondo.
- **Audio:** musica, voce fuori campo, dissolvenze, ducking, battiti con aggancio, montaggio a tempo,
  riduzione del rumore e cinque effetti vocali.
- **Automatismi:** inquadratura che segue il soggetto, testi e sticker che inseguono ciò che hanno sotto.
- **Rallentatore fluido:** fotogrammi generati nei tratti lenti, in un file a parte; tagli e audio non cambiano.
- **Anteprima leggera:** copie ridotte dei video 4K durante il montaggio; l'export legge gli originali.
- **Tracce:** silenzio, visibilità, blocco e ordine dei livelli.
- **Testo:** stili, animazioni, sottotitoli automatici con parola evidenziata.
- **Esportazione:** 720p, 1080p, 4K; 24, 30, 60 fps; HEVC e H.264; salvataggio in Foto.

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

Il rallentatore fluido non esiste nel simulatore: si compila solo con il primo e si prova solo su un iPhone.

## Prove su Codemagic

Alternativa quando i Mac di GitHub sono occupati. `codemagic.yaml` definisce due flussi, solo a mano:
**Compila l'app** e **Compila e prova nel simulatore**.

## Stato delle verifiche

- **Nucleo:** compilato ed eseguito con Swift 6.0.2, tutti i test superati.
- **Shader:** transizioni ed effetti eseguiti su CPU con immagini di prova.
- **Motore e interfaccia:** tipi controllati contro dichiarazioni sostitutive ricavate dalla documentazione Apple.
  La versione del 25 dicembre 2026 compilava e funzionava nei simulatori iOS 26.5 e 27.2; **le funzioni aggiunte
  dopo non sono ancora state compilate con Xcode**.
- **Mai provati:** iPhone reale, video 4K, sottotitoli, rimozione dello sfondo, microfono, effetti vocali,
  inseguimento del soggetto, salvataggio in Foto.

## Non ancora presenti

HDR e Log in anteprima ed export, libreria di effetti sonori, versione iPad.
