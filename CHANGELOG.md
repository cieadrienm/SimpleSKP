# Changelog — SimpleSKP

## 1.6.1 — 2026-12-11
- **Corrections 3D Gaussian Splats, raycasting & projection** :
  - Projection des vidéoprojecteurs et lumières de scène alignée sur la géométrie **tournée** (`worldModelPos`) dans `MetalSplatRenderer`.
  - Redessin garanti après fin de tri asynchrone (et tri de fin de course après refroidissement 160 ms) sous `rendersContinuously = false`, garantissant une dernière trame au repos parfaitement triée à `0 %` CPU.
  - Prise en compte du recadrage sphère/boîte, de la rotation `SplatEditState` et du plan de coupe `activeClipPlane` lors du raycasting 3DGS (`⌘D`, placement VP, double-clic recentrage).
  - Rotation exacte des harmoniques sphériques `SH1` à l'export `.spz`, validation anti-débordement entier avant allocation sur les en-têtes `.ply`/`.spz` malformés, et garde non-finie sur `SplatEditState` et `VideoProjector`.
- **Navigation, interface & conformité SimpleFamily** :
  - Correction de l'orientation à 90° du repère d'axes 3D HUD (`AxisGizmoView` aligné sur la base exacte `CameraRig.Pose` et rendu asynchrone `G46`).
  - Nettoyage complet en `deinit` des `CADisplayLink`, timers, moniteurs `NSEvent` et observateurs (`CameraRig`, `ViewportView`, `ViewportScene`, `MetalSplatRenderer`, `SpaceMouseController`, `DualShockController`).
  - Raccourci `H` opérationnel en mode 3D pour la vue à hauteur d'œil `1,70 m` (tout en conservant le masquage de calque sur les plans AutoCAD).
  - Correction du formatage des numéros de port (`:9150` / `:17950` sans séparateur de milliers en français) dans *Réglages* et la barre d'état.
  - Chiffres tabulaires `.monospacedDigit()` (`G54`) et libellés d'accessibilité localisés `.accessibilityLabel(...)` (`G53`) généralisés sur les boutons icônes, badges, inspecteurs et barres d'état.
  - Fenêtres *À propos* (titres non tronqués, `POINTS FORTS` actualisés 1.6), *Raccourcis* (toutes les lignes visibles sans troncature), *Guide* (nouvelle section *Scénographie, VP & Splats* et hauteur ajustée), *Réglages* (PS4/PS5 harmonisé), `Theme.swift` (`G51`), garde de visibilité sur le timer du profileur (`Windows.swift`) et formulation impersonnelle (`G55`).
- **Durcissement scène, mise à jour atomique & fenêtres compactes** :
  - `SimpleUpdater` (`G83`) : comparaison SemVer avec pré-versions (`1.0.0 > 1.0.0-beta.1`) et script de bascule atomique avec sauvegarde `$DEST.bak` et restauration automatique en cas d'échec.
  - Assainissement `NaN`/`Inf` dans `OSCCodec.Value` (`doubleValue`/`floatValue`), `VideoProjector` (`init`, `sanitize`, `beamAngleDegrees`, `setPanTilt`, `compatibleVideoProjectors`, `resolutionLabel`), repli sûr `Preferences.bool(_:)`, plafonnement (`512`) + coalescence des courbes projecteurs/coupes dans `OSCIncomingCoalescer`, délais `SO_RCVTIMEO`/`SO_SNDTIMEO` (5 s) + `EINTR` dans `RemoteControlServer` et version MCP `1.6.1`.
  - Barre d'outils adaptative sur fenêtres compactes (`1024×680`) : bascule automatique en icônes compactes avec infobulles complètes pour éviter toute troncature à droite.

## 1.6.0 — 2026-12-07
- **Édition, recadrage & export 3D Gaussian Splats (`.ply` SH0–SH3)** :
  - Inspecteur dédié d'édition de splats (`SplatEditInspectorView`, `SplatTransformAndCrop`) : recadrage interactif 3D, translation/rotation/échelle avec rotation exacte des harmoniques sphériques SH1–SH3, filtrage des flotteurs et export `.ply` binaire.
- **Pilotage caméra 6D SpaceNavigator / SpaceMouse & Manette PS4 DualShock 4 / PS5 DualSense** :
  - Prise en charge native sans pilote (`IOHIDManager` / `GameController.framework`), moteur physique caméra $C^2$ amorti (`CameraPhysics`), modes Orbite / Vol libre 6D et allures progressives (`0 %` CPU au repos).
- **Fiabilité, sécurité mémoire & lecteurs 3D/CAD/3DGS** :
  - Correction de la libération HID SpaceMouse (`IOHIDDeviceRegisterInputReportCallback` désenregistré avant `DeviceContext`), des fuites d'observateurs `DocumentModel` (`deinit`), du pont Syphon/NDI (boîte faible thread-safe, arrêt NDI non bloquant, shoulder filmique HDR), et du multi-documents Art-Net (`addObserver` + coalescing 60 Hz).
  - Résolution fiable des fixtures OFL custom dans `ProjectorCatalog.spec(for:)`, classification DMX étendue (`CMY`, `coldWhite`, `colorMacro`), échelle DMX `0–255` sur la conduite Millumin, et persistance des cues Millumin + signets caméra dans `.sskp` et l'historique Annuler/Rétablir.
  - Corrections lecteurs 3D : bitshift quaternion SPZ v3, arêtes de contour par position dans `Mesh3DReader`, `polylist` Collada, paires DXF / `SOLID` / `basePt` AutoCAD, et garde anti-cycle `.sskp`.
- **Performance ProMotion 120 Hz & `0 %` CPU au repos (`G42`/`G46`)** :
  - `CADisplayLink` natif dans `CameraRig`, badge FPS piloté par événements (zéro timer permanent au repos), suppression du blocage GPU `waitUntilCompleted()` dans `VideoProjectorRenderer` (sonde de rebond $16 \times 16$ asynchrone), counting-sort 3DGS optimisé L1 (`4 096` buckets), et raycast de survol plafonné à 60 Hz.
- **Scénographie & Rendu 16 slots GPU** :
  - Déblocage des **16 slots GPU simultanés**, *Soft-Edge Blending* (gauche/droite/haut/bas + gamma), **carte de recouvrement multi-VP (`0 / 1 / 2+`)**, **plans de coupe (`X/Y/Z`)** sur maillages et 3DGS, éclairage projecteur sur **3D Gaussian Splats**, définition surfacique (`mm/px` et `px/m`), calculateur inverse d'optiques compatibles, **fiche technique tournée (Markdown / CSV)**, signets caméra et **PDF vectoriel** enrichi (frustums VP + cote `⌘D`).
- **Parité MCP, HTTP `/v1`, OSC & OSCQuery** :
  - Ajout de 4 outils MCP (**12 outils** au total : `simpleskp_projector`, `simpleskp_millumin`, `simpleskp_section`, `simpleskp_techsheet`), nouveaux endpoints `/v1/millumin`, `/v1/section`, `/v1/bookmark`, `/v1/techsheet`, `/v1/project/save`, routes OSC/OSCQuery étendues (16 projecteurs, lumières, coupes, conduite Millumin, heatmap, Syphon) et correction de `simpleskp_snapshot` pour PDF/PNG.
- **Conformité SimpleFamily & Empaquetage** :
  - Mise à jour des feuilles *À propos* (bouton `↑ MAJ` ambre `G60`), *Raccourcis* (grille 2 colonnes adaptée 13"), *Aide* (`G55`), `SimpleUpdater` découplé d'AppKit, `Scripts/bundle.sh` (hash SHA-1, entitlements sur exécutables uniquement) et `Resources/SimpleSKP.entitlements`.

## 1.5.0 — 2026-11-09
- **Ouverture native des modèles Khronos glTF 2.0 / Binary GLB (`.glb`, `.gltf`) et Autodesk FBX (`.fbx`)** :
  - Lecteur natif sans dépendance externe (`GLTFReader`) prenant en charge les conteneurs `.glb` et `.gltf`, le graphe de scène complet avec conversion automatique $Y\text{-up} \to Z\text{-up}$ en mètres, les matériaux PBR, la sélection d'UV (`TEXCOORD_0` / `TEXCOORD_1`), `KHR_texture_transform`, les textures embarquées (`bufferView`), les couleurs par sommet (`COLOR_0`), les calques par nœuds/maillages, les caméras et les arêtes franches.
  - Lecteur natif Autodesk FBX binaire et ASCII (`FBXReader` via `ufbx` embarqué) avec conversion métrique et axe $Z$ vertical automatiques, instances, matériaux PBR/Phong, textures embarquées et caméras.
- **Rendu Metal ultra-optimisé des 3D Gaussian Splats (`.ply`, `.splat`, `.spz`) et Nuages de points 3D (`.ply`, `.xyz`, `.pts`, `.pcd`)** :
  - Décodage parallèle `mmap`, covariance 3D anisotrope + harmoniques sphériques `SH0–SH3`, tri spatial par code de Morton 30 bits, instanciation matérielle Metal en un seul appel de dessin (`MetalSplatRenderer`) et raycasting CPU par sous-blocs de 256 splats pour l'orbite, le double-clic et l'outil de mesure (`⌘D`).
- **Simulation d'éclairage scénique RGB / RGBW (12 slots GPU), Art-Net 4 & Conduite Millumin (`.millumin` + OFL)** :
  - Séparation stricte dans l'interface entre **Vidéoprojecteurs** (Syphon, NDI, *Lens Shift*, rapport `:1`) et **Lumières de scène** (gradateur, curseurs `R / G / B / W`, ouverture en degrés `°`, 4 couteaux/volets, focus, bouton `Douche 90°`).
  - Ajout du **Varytec Hero Wash 300 FC** (`6°–50°`, RGBW), du **Showtec Performer Profile Mini** et de l'**Eurolite LED PLL-480 QCL**, ainsi que de toute la librairie Open Fixture Library (`/Users/adrien/Library/Millumin/Light-fixtures`).
  - Évaluation 100 % analytique des faisceaux lumineux et couteaux dans le shader Metal via la texture de paramètres `sskp_projData` ($32 \times 16$ `.rgba32Float`, `0` rastérisation CPU) et mélange additif linéaire Lumière + Vidéo avec roll-off filmique.
  - Récepteur **Art-Net 4** temps réel (`UDP 6454`, prioritaire sur l'OSC) et import direct des lumières et états de conduite depuis les fichiers `.millumin`.

## 1.4.1 — 2026-10-29
- **Nouveaux modèles de vidéoprojecteurs Optoma** :
  - Ajout des modèles courte focale et ultra-courte focale **Optoma ZU606TSTe** (WUXGA `1920 × 1200` `16:10`, rapport fixe `0.79:1`, *Lens Shift* H `±10 %` / V `±20 %`, `6 300 lm`), **Optoma ZH450ST** (Full HD `1920 × 1080` `16:9`, rapport fixe `0.496:1`, offset vertical `+16 %`, `4 200 lm`) et **Optoma ZH406ST** (Full HD `1920 × 1080` `16:9`, rapport fixe `0.50:1`, offset vertical `+15 %`, `4 200 lm`).
- **Atténuation physique du flux lumineux selon l'angle d'incidence ($\theta$)** :
  - Loi de Lambert et chute aux angles rasants ($\cos^{1.35}\theta \cdot \operatorname{smoothstep}(0.0, 0.16, \cos\theta)$) directement dans le *shader modifier* Metal : une paroi normale au faisceau ($\theta = 0^\circ$) offre `100 %` de rendement lumineux, tandis qu'une incidence rasante ($\theta \to 90^\circ$) tend continûment vers `0 %` sans surcoût GPU.
- **Simulation de la réverbération lumineuse indirecte (inspirée de QuestVR Seine Musicale Auditorium)** :
  - Sonde colorimétrique 4-quadrants (`HG`, `HD`, `BG`, `BD`, $12 \times 12 = 144$ échantillons par quadrant, exaltation chromatique et galbe de luminance) couplée au lancer de rayons 3D des 4 quadrants d'impact (position 3D, normale de la paroi, albédo et facteur d'incidence) et curseur de **Réverbération indirecte (`0 % – 200 %`)**.

## 1.4.0 — 2026-10-28
- **Ouverture native des fichiers Collada (`.dae`) et Wavefront (`.obj`)** :
  - Lecteurs directs sans dépendance externe (`Mesh3DReader`) avec prise en charge des matériaux et textures `.mtl` ainsi que des scènes et transformations Collada, conversion automatique d'unités et d'axe vertical (`Y-up` / `Z-up`).
- **Simulation optique de vidéoprojecteurs (`VP`) & Projets `.sskp` (`hiddenFeatures`)** :
  - Activation par `⌘⌥-clic` sur `Adrien Mondot` dans la fenêtre *À propos* (badge vert `hiddenFeatures`).
  - Modèle optique précis (**Optoma ZU920ST** WUXGA `1920 × 1200` `16:10`, rapport `0.65–0.75:1`, *Lens Shift* H `±25 %` et V `±55 %`, `9 800 lm`, ainsi qu'**Optoma ZU920T** et **Optoma ZU725TST**) avec calcul exact du frustum asymétrique hors-axe.
  - Occlusion géométrique réelle par passe de profondeur métrique Metal hors-écran (`r32Float`, `1024 × 1024` par VP) et *shader modifier* SceneKit : l'image projetée s'arrête sur le premier obstacle et ne traverse jamais la matière.
  - Placement et visée 3D au clic sur la géométrie, mires de calage intégrées (*Grille 16:10*, *Barres de couleur*, *Cadre blanc*, *Image personnalisée*) et sauvegarde/ouverture de projets `.sskp` (`⌘S` / `⇧⌘S`).
- **Annuler / Rétablir sur 100 niveaux (`⌘Z` / `⇧⌘Z`)** :
  - Historique à 100 niveaux avec fusion automatique des glissages continus de curseurs couvrant les vidéoprojecteurs, les calques, l'éclairage, les styles de rendu, les mesures et la caméra.
- **Ergonomie AutoCAD & Mesures (`⌘D`)** :
  - Raccourci `H` en mode AutoCAD pour masquer rapidement l'objet ou le calque sélectionné/survolé, construction visuelle didactique calque par calque au chargement, désactivation du survol sur les fichiers `.skp` pour préserver la lisibilité, et synchronisation immédiate de l'outil de mesure (`⌘D`) avec la caméra.

## 1.3.0 — 2026-10-26
- **Import AutoCAD `.dwg` / `.dxf` direct en mémoire & construction progressive** :
  - Lecture directe en mémoire des fichiers `.dwg` et `.dxf` en une seule passe (sans sérialisation `.skp` intermédiaire sur disque), mise à l'échelle automatique selon `$INSUNITS`, couleurs de calques et d'entités AutoCAD, et suivi de progression en direct (blocs, calques, arêtes, faces).
  - Construction progressive calque par calque dans le viewport avec affichage immédiat.
- **Outil de mesure interactif (`⌘D`) intégré dans la passe Metal SceneKit** :
  - Magnétisme sur les sommets, milieux et arêtes, affichage de la distance 3D et des composantes $\Delta X / \Delta Y / \Delta Z$ directement dans le graphe SceneKit (`modelRoot`) pour suivre le panoramique, le zoom et l'orbite sans aucun retard de trame.
- **Sélection et survol dans la vue 3D/2D** :
  - Surlignage au survol, clic pour sélectionner le calque correspondant dans l'arborescence, raccourci `⌫` pour masquer rapidement le calque sélectionné et inertie fluide du défilement/zoom 2D et 3D.

## 1.2.0 — 2026-10-25
- **Pilotage OSC, OSCQuery (`OSCScore`), API HTTP `/v1` & serveur MCP (`simpleskp-mcp`)** :
  - Serveur **OSC UDP** sur le port **`9150`** (`SIMPLESKP_OSC_IN_PORT`) et retour OSC en direct sur **`127.0.0.1:9151`** (`SIMPLESKP_OSC_OUT_PORT`, activable dans les Réglages).
  - Serveur **OSCQuery & API HTTP `/v1`** sur le port **`17950`** (`SIMPLESKP_API_PORT`) annoncé automatiquement en **Bonjour (`_oscjson._tcp.` et `_osc._udp.`)** pour une découverte zéro-conf dans **OSCScore** : pistes 3D `Vec3` pour `/simpleskp/camera/position`, `/simpleskp/camera/target` et `/simpleskp/light/position`, pistes 2D pour `/simpleskp/camera/orientation` et `/simpleskp/sun/angles`, piste couleur `RGBA` pour `/simpleskp/backdrop/color`, et pistes scalaires/triggers pour `/simpleskp/camera/fov`, `/simpleskp/camera/focal`, `/simpleskp/camera/exposure`, scènes, calques et styles de rendu.
  - Serveur **MCP (`simpleskp-mcp`)** livré dans `SimpleSKP.app/Contents/MacOS/simpleskp-mcp` avec 8 outils (`simpleskp_state`, `simpleskp_help`, `simpleskp_open`, `simpleskp_camera`, `simpleskp_scene`, `simpleskp_layers`, `simpleskp_rendering`, `simpleskp_snapshot`).
- **Réglages fins de la caméra & Optique (`camera.aperture` dans la barre d'outils)** :
  - Réglage continu de l'**angle d'ouverture vertical (FOV)** de `10°` à `120°` et de la **focale équivalente 24×36 (`mm`)** avec 5 objectifs rapides (`14 mm`, `24 mm`, `35 mm`, `50 mm`, `85 mm`).
  - Positionnement exact de la caméra en mètres (**X, Y, Z**) avec boutons de pas `±0,5 m`, raccourcis **`Œil 1,70 m`**, **`Au centre`** et **`Horizon 0°`**.
  - Réglage direct de l'**orientation** (**Azimut / Lacet** `-180°…180°` et **Inclinaison / Tangage** `-89°…89°`, distance à la cible) et de l'**exposition HDR** (`-3,0…+3,0 EV`).
- **Contraste adaptatif du filaire & des arêtes** : la couleur des arêtes vectorielles et du mode **Filaire** (`wireframe`) s'adapte automatiquement à la luminance du fond (**Studio sombre**, **Ciel architectural**, **Papier chaud** ou **Couleur personnalisée** quelle qu'elle soit) avec compensation HDR pour rester parfaitement contrastée en toutes circonstances.
- **Puissance lumineuse logarithmique & Lumière ambiante réglable** :
  - Échelle **logarithmique** (`0 %…300 %`, exposant `2,6`) sur les curseurs de puissance lumineuse (ponctuelle et solaire) offrant une finesse de réglage au dixième de pourcent dans les basses valeurs.
  - Nouveau curseur **Lumière ambiante** (`0 %…200 %`, également pilotable en OSC `/simpleskp/lighting/ambient` et MCP) contrôlant ce qui reste lorsque les lumières sont à `0 %` (noir complet possible à `0 %`).
- **Export en PDF vectoriel (`⌥⌘E`)** : bouton dans la barre d'outils (`doc.richtext`), entrée `Fichier ▸ Exporter en PDF vectoriel…` (`⌥⌘E`) et endpoint HTTP/MCP (`POST /v1/pdf`, `simpleskp_snapshot` avec `format: "pdf"`) projetant les faces, les arêtes non adoucies, la grille et les axes XYZ en **chemins vectoriels PDF 100 % natifs** (`CGContext` PDF, perspective ou parallèle, tri en profondeur et suppression des lignes cachées en mode ombré).
- **Transition de scène ralentie 10× avec `⇧` (`Shift`)** : maintenir `⇧` lors d'un clic sur une scène, sur les boutons `‹` / `›` ou via `⇧⌘[` / `⇧⌘]` effectue un travelling de **3,5 s** (au lieu de `0,35 s`).
- **Déplacement caméra au clavier 4× plus progressif** : vitesse nominale réduite d'un facteur 4 (`diagonale / 32`, bornée à `0,125…12,5 m/s`).
- **Masquage et affichage animés de la barre latérale (`⌥⌘S`)** : transition fluide en glissement et fondu (`0,22 s`).
- **Éclairage ponctuel calibré** : intensité nominale (`100 %`) portée à `2 600 lm` avec atténuation douce à longue portée et redessin immédiat de la vue 3D à chaque modification des curseurs.

## 1.1.0 — 2026-10-25
- **Barre d'outils complète (`TopBar`)** : accès direct à toutes les fonctions sans passer par les menus ou les raccourcis (ouverture, Finder, SketchUp, réinitialisation de la vue `Z`, zoom étendu `⇧Z`, vues standard `Iso`/`Dessus`/`Face`/`Droite`/`Arrière`/`Gauche`/`Dessous`, bascule Perspective/Parallèle, mode Vol libre, styles de rendu, arêtes, ombres, mode d'éclairage Soleil/Ponctuel, réglage du soleil/lumière/SSAO/fond, grille & axes, sélecteur de scènes, copie et export PNG).
- **Touche `Z` pour réinitialiser la vue** (et `⇧Z` pour le zoom étendu) + repère d'orientation 3D interactif (axes X rouge, Y vert, Z bleu) et barre de zoom rapide en surimpression de la vue 3D.
- **Éclairage Soleil ou Ponctuel (`⌥⌘L`)** :
  - Bascule entre l'éclairage solaire directionnel (azimut `-180°…180°`, hauteur `8°…85°`, ombres portées `⌥⌘O`) et un éclairage ponctuel omnidirectionnel.
  - Détection automatique des lumières/projecteurs présents dans la scène `.skp` (`light`, `lumière`, `spot`, `projecteur`, `fresnel`, `découpe`, `svoboda`, etc.) ou création automatique d'une lumière par défaut au milieu de la géométrie, avec réglage des coordonnées **X, Y, Z** en mètres, de l'**intensité** (`10 %…300 %`) et repère 3D filaire.
- **Rendu architectural enrichi, importance SSAO & couleur du fond personnalisée** :
  - Contre-jour céleste directionnel (`skyFill`) éliminant les faces bouchées à contre-jour, exposition HDR et contraste affinés.
  - 4 styles de rendu en direct (**PBR texturé**, **Maquette blanche**, **Rayons X**, **Filaire**).
  - Réglage continu de l'**importance de l'occlusion ambiante SSAO** (`0 %` à `200 %`, défaut `70 %`, `⌥⌘A`).
  - Choix du **fond de scène** parmi **Ciel architectural**, **Studio sombre**, **Papier chaud** ou **Couleur personnalisée** (`ColorPicker` natif + 6 pastilles rapides).
  - **Grille au sol avec axes XYZ** (`⌥⌘G`).
- **Barre latérale enrichie** : recherche/filtrage instantané des calques, boutons **Tout / Aucun**, mode **Solo** au survol d'un calque, navigation rapide entre scènes (`‹` / `›`) et inspecteur **Modèle & Matériaux** (dimensions, statistiques, nuancier des matériaux).
- **Export PNG (`⇧⌘E`)** et retour visuel lors de la copie d'image (`⌘C`).
- **Fenêtres À propos, Guide d'utilisation, Raccourcis et Réglages harmonisées (`SimpleFamily`)** : icône vectorielle `SKPHeroGraphic`, pastille de version copiable, grille `POINTS FORTS`, lien cliquable vers **`https://adrien-m.net`** (`Adrien Mondot · cie Adrien M`), manuel interactif à 2 colonnes et section Confidentialité.

## 1.0.0 — 2026-10-25
- Première version de **SimpleSKP** (**cie Adrien M**) : visualiseur SketchUp natif, sans dépendance.
- Lecture des `.skp` (SketchUp 8 à 2023) par `SketchUpAPI.framework` ; vignette PNG du fichier affichée avant la 3D, chargement en arrière-plan.
- Affichage SceneKit : faces par lot, composants instanciés, arêtes non adoucies, textures, transparence, rendu à la demande.
- Déplacement : quatre façons qui coexistent — orbite fluide avec inertie autour du point visé, éditeur de jeu (clic droit + ZQSD/WASD), gestes trackpad, vol libre (⌥⌘F) ; zoom vers le curseur, recentrage au double-clic, zoom étendu (⇧Z).
- Rendu « réaliste doux » : matériaux physiques, soleil avec ombres douces en cascades, ciel dégradé, occlusion ambiante, HDR ; interrupteurs Ombres (⌥⌘O) et Occlusion ambiante (⌥⌘A).
- Instances fusionnées par ensemble de calques et matériau : salle de 97 Mo en iso 17 → 180 i/s (118 i/s ombrée), « VUE DESSUS COUPE » 10 → 128 i/s (52 ombrée), « FOH » 208 i/s ombrée, scène construite en 0,15 s ; géométrie en une seule copie mémoire (empreinte 1,2 Go au lieu de 1,8 Go en vue du fichier).
- Scènes (caméra animée, calques masqués), calques avec visibilité immédiate, vues standard (⌘1…⌘7), perspective / parallèle, arêtes, copie d'image, ouverture dans SketchUp.
- Barre d'état : version SketchUp, faces, arêtes, composants, dimensions en mètres, temps de chargement.
- Interface française et anglaise ; feuilles À propos, Raccourcis, Aide, Mise à jour, Réglages.
- Ligne de commande : `--version`, `--self-test`, `--snapshot`, `--lang`.
- Le SDK SketchUp est embarqué : `Scripts/bundle.sh` livre `SketchUpAPI.framework` dans `SimpleSKP.app/Contents/Frameworks` (aminci, sans en-têtes, re-signé avec l'identité de l'app) ; SketchUp n'a pas besoin d'être installé.
- Calques masqués construits à la demande : leurs instances restent vides jusqu'au premier affichage (scène de la salle en 0,6 s au lieu de 2,95 s).
- Le framework du SDK C de SketchUp (Trimble) est embarqué dans l'app sous la licence du SDK SketchUp ; le code de SimpleSKP est GPL v3.
