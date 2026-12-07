# SimpleSKP

Visualiseur **3D, CAD & Scénographie** natif et léger pour macOS (zéro dépendance, Metal / SceneKit), dans la lignée de **SimpleAudio**, **SimplePJ**, **SimpleVectorizer** et **SimpleText** (**cie Adrien M** — [adrien-m.net/software](https://adrien-m.net/software)). Ouvre directement **SketchUp (`.skp`)**, **AutoCAD (`.dwg`, `.dxf`)**, **Khronos glTF/GLB (`.glb`, `.gltf`)**, **Autodesk FBX (`.fbx`)**, **Collada (`.dae`)**, **Wavefront OBJ (`.obj`)**, **3D Gaussian Splats (`.ply`, `.splat`, `.spz`)**, **nuages de points (`.xyz`, `.pts`, `.pcd`)** et **projets scénographiques `.sskp`**. Le SDK C SketchUp (`SketchUpAPI.framework`) est livré dans l'app : **SketchUp n'a pas besoin d'être installé**. Les maquettes source ne sont jamais modifiées.

## Fonctionnalités

- **Barre d'outils complète (`TopBar`)** : vues standard, projections, styles de rendu, éclairage, scènes, mesures, captures, sortie Syphon, SpaceNavigator et manette PS4/PS5 accessibles à la souris avec infobulles détaillées.
- **3D instantanée & fluidité ProMotion 120 Hz (`0 %` CPU au repos)** : vignette immédiate pour les `.skp`, chargement asynchrone en arrière-plan, animation `CADisplayLink` synchrone à l'écran uniquement pendant le mouvement et badge FPS piloté par événements.
- **Rendu architectural & scénographique Metal** :
  - **4 styles de rendu en direct** : **PBR** (texturé réaliste doux), **Blanc** (maquette architecturale en plâtre mat), **Rayons X** (faces semi-transparentes) et **Filaire**.
  - **Éclairage Soleil ou Ponctuel (`⌥⌘L`)** : soleil directionnel orientable (azimut `-180°…180°`, hauteur `8°…85°`, ombres douces `⌥⌘O`) ou éclairage ponctuel omnidirectionnel avec ombres portées.
  - **16 slots GPU simultanés (Vidéoprojecteurs & Lumières de scène)** : simulation optique exacte (Optoma, Panasonic, Epson EB-L1755U, *Throw Ratio*, *Lens Shift*, définition `mm/px` & `px/m`, *Soft-Edge Blending*, carte de recouvrement multi-VP `0 / 1 / 2+`, réverbération indirecte GPU, calculateur d'objectifs compatibles, fiche technique Markdown/CSV), éclairage scénique RGB/RGBW analytique (Varytec, Showtec, Eurolite, librairie **OFL**), réception **Art-Net 4 (`UDP 6454`)** et import de conduite **Millumin (`.millumin`)**.
  - **Plans de coupe / sections interactives** (`X`, `Y`, `Z` + inversion) sur maillages et **3D Gaussian Splats** (qui reçoivent également la projection des VP et lumières).
  - **Importance de l'occlusion ambiante SSAO** (`0 %…200 %`, `⌥⌘A`), **fond de scène personnalisable** (Ciel architectural, Studio sombre, Papier chaud, couleur libre) et **grille/axes XYZ** (`⌥⌘G`).
- **Scènes, Calques, Signets & Mesures (`⌘D`)** : scènes SketchUp (`⌘[` / `⌘]`, `⇧` = 10× plus lent), signets caméra sauvegardés dans `.sskp`, filtrage/groupes/Solo des calques, outil de mesure magnétique (`⌘D`, sommets/milieux/arêtes) et export **PDF vectoriel (`⌥⌘E`)** incluant frustums VP et cote active.
- **Vues standard & Optique** : Iso, Dessus, Face, Droite, Arrière, Gauche, Dessous (`⌘1…⌘7`), **Réinitialiser la vue (`Z`)**, **Zoom étendu (`⇧Z`)**, **Hauteur d'œil 1,70 m (`H`)**, FOV `10°…120°`, focale 24×36 (`14–85 mm`) et exposition HDR (`-3…+3 EV`).
- **Périphériques 3D natifs sans pilote** : **3Dconnexion SpaceNavigator / SpaceMouse** (`ORB` / `6D` $C^2$ avec neutralisation PowerMate) et **manettes PS4 DualShock 4 / PS5 DualSense** (mode drone **DJI Mode 2**, allures *Cine / Normal / Sport*, couche *Sculpture Scène* VP/Lumières, pavé tactile, gyroscope et haptique).
- **Sortie vidéo Syphon (`⌥⌘Y`) & Profileur de frame (`⌥⌘M`)** : diffusion temps réel de la vue 3D vers Millumin / eMotion et profileur CPU/GPU/VRAM intégré.
- **Pilotage OSC, OSCScore (`_oscjson._tcp.`), API HTTP `/v1` & MCP (`simpleskp-mcp`)** :
  - **OSC UDP entrée** sur `0.0.0.0:9150` (`SIMPLESKP_OSC_IN_PORT`) et **retour OSC UDP** sur `127.0.0.1:9151` (`SIMPLESKP_OSC_OUT_PORT`).
  - **OSCQuery & API HTTP `/v1`** sur `:17950` (`SIMPLESKP_API_PORT`), annoncés en Bonjour pour **OSCScore** (caméra, scènes, calques, rendu, 16 projecteurs/lumières, conduite Millumin, plan de coupe, carte de recouvrement, Syphon).
  - **Serveur MCP** `SimpleSKP.app/Contents/MacOS/simpleskp-mcp` exposant **12 outils** (`simpleskp_state`, `simpleskp_help`, `simpleskp_open`, `simpleskp_camera`, `simpleskp_scene`, `simpleskp_layers`, `simpleskp_rendering`, `simpleskp_snapshot`, `simpleskp_projector`, `simpleskp_millumin`, `simpleskp_section`, `simpleskp_techsheet`).
- **Annuler / Rétablir (`⌘Z` / `⇧⌘Z`)**, **enregistrement `.sskp` (`⌘S` / `⇧⌘S`)**, **copie d'image (`⌘C`)**, **export PNG (`⇧⌘E`)**, **export PDF vectoriel (`⌥⌘E`)** et **ouverture dans SketchUp (`⇧⌘O`)**.

## Manipulation

Quatre façons coexistent ; un clic ou une touche arrête tout mouvement en cours.

| Geste | Effet |
|---|---|
| Glisser | Orbite autour du point visé, avec inertie |
| ⇧-glisser ou bouton du milieu | Panoramique |
| Molette | Zoom vers le curseur |
| Double-clic | Recentrer et approcher le point |
| `Z` | Réinitialiser la caméra à la vue initiale |
| `⇧Z` | Zoom étendu sur l'ensemble des objets visibles |
| Clic droit tenu | Regarder autour (éditeur de jeu) |
| ZQSD (WASD en QWERTY) ou flèches | Avancer, reculer, pas de côté (touches physiques) |
| Espace ou E / C | Monter / descendre |
| ⇧ avec les touches | Quatre fois plus vite |
| Molette avec clic droit tenu | Vitesse de déplacement |
| Deux doigts (trackpad) | Orbite, ou zoom (Réglages, pour la Magic Mouse) |
| ⌥ + deux doigts | Panoramique |
| Pincer | Zoom vers le curseur |
| Rotation à deux doigts | Tourner autour de la verticale |
| ⌥⌘F | Vol libre : la souris oriente sans clic, le clavier déplace, Échap pour sortir |

## Raccourcis

| Raccourci | Action |
|---|---|
| ⌘O | Ouvrir… (`.skp`, `.dwg`, `.dxf`, `.glb`, `.gltf`, `.fbx`, `.dae`, `.obj`, `.ply`, `.splat`, `.spz`, `.sskp`) |
| ⌘S / ⇧⌘S | Enregistrer / Enregistrer sous le projet scénographique (`.sskp`) |
| ⌘Z / ⇧⌘Z | Annuler / Rétablir |
| ⌘W | Fermer |
| ⇧⌘O | Ouvrir dans SketchUp |
| ⌘C | Copier l'image dans le presse-papiers |
| ⇧⌘E | Exporter l'image en PNG… |
| ⌥⌘E | Exporter la vue en PDF vectoriel… |
| ⌥⌘S | Afficher / masquer la barre latérale |
| ⌥⌘I | Inspecteur Vidéoprojecteurs / Lumières |
| ⌥⌘Y | Diffuser / couper la sortie vidéo Syphon |
| ⌥⌘M | Profileur de frame (FPS / CPU / GPU) |
| ⌘E | Arêtes |
| ⌥⌘G | Grille au sol et axes XYZ |
| ⌥⌘P | Perspective / parallèle |
| ⌥⌘O | Ombres portées |
| ⌥⌘L | Éclairage Soleil / Ponctuel |
| ⌥⌘A | Occlusion ambiante SSAO |
| ⌘D | Outil de mesure avec magnétisme (Points / Milieux / Arêtes) |
| Z / ⇧Z | Réinitialiser la vue initiale / Zoom étendu |
| H | Vue humaine (hauteur d'œil 1,70 m) |
| ⌥⌘F | Mode vol libre (Échap pour sortir) |
| ⌘[ / ⌘] | Scène précédente / suivante (`⇧` : 10× plus lent) |
| ⌘1 … ⌘7 | Iso, dessus, face, droite, arrière, gauche, dessous |
| ⌘, · ⌘? · ⌘/ | Réglages · Guide d'utilisation · Raccourcis clavier |

## Prérequis

- **macOS 15** ou plus.
- C'est tout : le SDK SketchUp est dans `SimpleSKP.app/Contents/Frameworks`. **SketchUp est facultatif** ; installé, il sert à « Ouvrir dans SketchUp » (⇧⌘O), sinon la commande est masquée.
- Pour compiler : `Scripts/bundle.sh` embarque le framework pris dans `$SKETCHUP_SDK`, sinon `Vendor/SketchUpAPI.framework` (SDK C officiel téléchargé chez Trimble, jamais commité), sinon la copie du même SDK livrée avec Unity (`/Applications/Unity/Hub/Editor/*/Unity.app/Contents/Frameworks`, la plus récente). Il échoue sans SDK.

## Compilation & Installation

```bash
# Assembler build/SimpleSKP.app et l'installer dans /Applications (INSTALL=0 pour ne pas installer)
Scripts/bundle.sh

# Suite de tests
swift test

# Auto-test et capture PNG hors écran
.build/debug/SimpleSKP --self-test [fichier.skp]
.build/debug/SimpleSKP --snapshot /tmp/simpleskp.png [fichier.skp]
```

## Ligne de commande

```bash
SimpleSKP --version
SimpleSKP --self-test [fichier.skp]            # en-tête, framework, scène synthétique, fichier réel, PNG
SimpleSKP --snapshot sortie.png [fichier.skp]  # photographie la fenêtre avec le modèle chargé
SimpleSKP --lang fr|en                         # langue de l'interface
```

## Performance

| Mesure | Cible | Mesuré |
|---|---|---|
| Lancement du binaire → capture PNG du petit modèle affiché | < 0,3 s pour la vignette | 0,9 s au total (vignette d'abord, lecture 0,18 s comprise) |
| `04-Monticule.skp` (157 Ko) → 3D visible | < 0,5 s | lecture 0,18 s |
| `MM_Arles_3D_V003.skp` (45 Mo, 35 textures) → 3D | < 4 s (lecture API 1,9 s) | lecture 2,3 s + scène 0,13 s ; lancement de l'app empaquetée (SDK embarqué seul) → capture 3,9 s |
| `B-SEINE MUSICALE…V40.skp` (97 Mo, 14 758 composants, 641 572 arêtes, 151 calques) → 3D | < 7 s (lecture API 2,9 s) | lecture 3,7 s + scène 0,15 s (2,95 s avant les calques à la demande et la fusion des instances) ; lancement de l'app empaquetée (SDK embarqué seul) → capture 4,9 s |
| Orbite sur la salle | 60 i/s sur Apple Silicon | M2 Max, 2760 × 1640, MSAA ×4, `SCNRenderer`, instances fusionnées, rendu ombré (ombres + occlusion) : caméra du fichier 142 i/s ; iso 118 i/s (17 avant la fusion) ; « VUE DESSUS COUPE » 53 i/s (10 avant, 128 sans ombrage) ; « FOH » 207 i/s ; Arles > 400 i/s ; scène construite en 0,15 s |
| Mémoire | ≤ 3 × la taille du fichier | salle : empreinte 1,2 Go une fois la vue du fichier affichée, 1,5 Go en iso, 2,5 Go après « VUE DESSUS COUPE » (calques en plus) ; `--snapshot` de la salle avec le rendu final : pic d'empreinte 1,28 Go, RSS max 1,78 Go ; Arles : pic 0,47 Go |
| Binaire | ≈ 3 Mo | 1,4 Mo en release, 2,7 Mo empaqueté avec l'icône ; 13 Mo avec le SDK SketchUp (11 Mo, aminci à arm64, sans en-têtes) |

Mesuré le 25 octobre 2026 sur Apple Silicon, build release, cache disque chaud (`.build/release/SimpleSKP --snapshot` et `--self-test`, deux passes identiques).

## Crédits & Licence

**Adrien Mondot · cie Adrien M** (Compagnie Adrien M — [adrien-m.net](https://adrien-m.net)) — Bundle ID : `net.cieadrienm.simpleskp`.
SketchUp est une marque de Trimble Inc. ; SimpleSKP n'en est ni affilié ni approuvé.
Le framework du SDK C de SketchUp (Trimble) est embarqué dans l'app sous la licence du SDK SketchUp ; le code de SimpleSKP est GPL v3 (voir [`LICENSE`](LICENSE)).
