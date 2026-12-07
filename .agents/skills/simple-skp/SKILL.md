---
name: simple-skp
description: >-
  Expert 3D stage model inspection, camera framing, and video projector placement & calibration
  for SimpleSKP (macOS) via local MCP tools (simpleskp_*), HTTP API (/v1 on port 17950), and .sskp projects.
  Activate this skill whenever viewing SketchUp (.skp), AutoCAD (.dwg, .dxf), Collada (.dae), Wavefront (.obj),
  Autodesk FBX (.fbx), Khronos glTF/GLB (.glb, .gltf), 3D Gaussian Splats (.ply, .splat, .spz), or Point Clouds (.xyz, .pts, .pcd) files,
  planning video projections, calculating throw ratios or lens shifts, verifying optical coverage/occlusions,
  or calibrating stage projectors.
---

# SimpleSKP — 3D Inspection & Video Projection Skill (`cie Adrien M`)

Ce skill fournit l'expertise complète pour manipuler **SimpleSKP**, le visualiseur 3D natif macOS de la **cie Adrien M** pour maquettes SketchUp (`.skp`), plans CAD (`.dwg`, `.dxf`), modèles 3D (`.dae`, `.obj`, `.fbx`, `.glb`, `.gltf`), **3D Gaussian Splats** (`.ply`, `.splat`, `.spz`) et **nuages de points 3D** (`.ply`, `.xyz`, `.pts`, `.pcd`), et exploiter son **moteur optique intégré de simulation de vidéoprojecteurs** (placement dans l'espace scénique, réglage optique fin, calculs de couverture, décentrement lens shift, et occlusions d'ombres portées).

---

## 1. Formats 3D, CAD, Gaussian Splats & Nuages de Points Pris en Charge

- **Maquettes & Modèles 3D surfaciques** :
  - `.skp` (SketchUp 3 à 2026 via SDK C embarqué)
  - `.glb` et `.gltf` (Khronos glTF 2.0 binaire et JSON : graphe de scène complet, conversion automatique $Y\text{-up} \to Z\text{-up}$ métrique, matériaux PBR, sélection `TEXCOORD_0` / `TEXCOORD_1` et `KHR_texture_transform`, textures embarquées `bufferView` / `data:` / externes, couleurs par sommet `COLOR_0`, arêtes d'architecture et caméras)
  - `.fbx` (Autodesk FBX binaire et ASCII via `ufbx` embarqué, conversion métrique et axe $Z$ vertical automatiques, instances, matériaux PBR, textures embarquées/externes, calques et caméras)
  - `.dae` (Collada) et `.obj` (Wavefront OBJ + `.mtl`)
- **Plans & Dessins CAD** :
  - `.dwg` et `.dxf` (AutoCAD, calibration métrique automatique, recentrage géodésique et cadrage 2D vue de dessus)
- **3D Gaussian Splats & Nuages de Points (Rendu GPU Metal instancié)** :
  - `.ply` : auto-détection entre **3D Gaussian Splats** (covariance 3D anisotrope + harmoniques sphériques SH0–SH3), **Nuage de points 3D** et **Maillage polygonal** (binaire Little/Big Endian et ASCII)
  - `.splat` : format 3DGS compact 32 octets/splat (`antimatter15`)
  - `.spz` : format 3DGS compressé gzip (`NGSP` v1–v3 Niantic / Scaniverse)
  - `.xyz`, `.pts`, `.pcd` : nuages de points LiDAR / scanner 3D (ASCII et binaire)
  - Tous les nuages de points et Gaussian Splats supportent le raycasting CPU rapide (blocs de Morton de 256 splats) pour le pivot d'orbite, le double-clic de recentrage, l'outil de mesure (`⌘D`) et les styles de rendu (*Texturé*, *Maquette*, *Rayons X*, *Filaire/Points*).

---

## 2. Principes de Navigation & Coordonnées Scéniques

- **Système de coordonnées** :
  - Unités : **Mètres**, convention scénographique **$Z$ vertical** (haut).
  - Le plan $(X, Y)$ correspond au sol de scène ($+X$ cour / droite, $-X$ jardin / gauche, $+Y$ lointain, $-Y$ face).
- **Navigation & Caméra unique $C^2$ (`CameraRig` + `SpaceMouseController`)** :
  - Caméra à continuité mathématique $C^2$ (interpolation quintique d'Hermite `QuinticHermiteScalar`, `C2PointerChannel` d'ordre 3 et `C2VelocityServo` d'ordre 2, ProMotion 60–120 Hz uniquement pendant le mouvement, `0 %` CPU/GPU au repos).
  - **Souris 3D 3Dconnexion SpaceNavigator / SpaceMouse native sans pilote** (`IOHIDManager` + neutralisation complète du pilote système `DriverKit-GriffinPowerMate`) :
    - Mode par défaut **Orbite autour de la cible (`ORB`)** : gauche/droite = azimut autour de `target`, tirer/appuyer = élévation $+Z$ avec coussin zénith/nadir (panoramique XY sur plan CAD 2D), pousser/tirer **ou** tourner la molette = zoom radial logarithmique $C^2$ (`orthographicScale` en projection parallèle), inclinaison/roulis ignorés.
    - Mode **Survol libre 6 axes (`6D`)** : bascule momentanée avec `⌥ Option` ou permanente via le badge `ORB` / `6D` de la barre supérieure, `Présentation › Mode SpaceMouse` ou `Réglages`. `⇧` accélère (`×3,4`), bouton gauche = `Z` (réinitialiser), bouton droit = `⇧Z` (zoom étendu).
  - **Manette PS4 DualShock 4 / PS5 DualSense native macOS (`GameController.framework` + `CoreHaptics`, standard Drone DJI Mini 4 Pro Mode 2 `dualshock-3d`, Bluetooth & USB, `0 %` CPU au repos)** :
    - **3 couches avec retour barre LED RGB** (et option *Régie Noire LED éteinte* + *Pilotage en arrière-plan* pendant Millumin / OSCScore) :
      1. **`PS4·ORB` — Orbite Spotlight / POI (LED Ambre — défaut)** : `Stick D` = orbite azimutale (`X`) + approche/recul logarithmique $C^2$ (`Y`) ; `Stick G` = altitude/élévation verticale (`Y`) + décentrement latéral fin de la cible (`X`) (ou panoramique XY sur plan CAD 2D) ; `L2/R2` = hauteur verticale `Z` de la cible (`L2` descend, `R2` monte) ; `Croix ↑/↓` = focale optique 24×36 continue ; `Croix ←/→` = projecteur précédent/suivant ; `L1/R1` = scène SketchUp ou colonne Millumin précédente/suivante ; `✕` = `Z`, `○` = `⇧Z`, `□` = style de rendu, `△` = frustums 3D.
      2. **`PS4·6D` — Vol Drone DJI Mode 2 (LED Cyan — clic `R3`)** : `Stick G` = Gaz/Altitude verticale `+Z` (`Y`) + Lacet/Cap (`X`, horizon verrouillé) ; `Stick D` = Avancer/Reculer à plat dans le plan horizontal `X/Y` indépendant de la nacelle (`Y`) + Glisser Gauche/Droite (`X`) ; `L2/R2` = Molette Nacelle (`Gimbal Pitch` : `L2` plongée bas, `R2` relève haut) ; `L3` = 3 allures DJI (*Cine* `×0,32`, *Normal* `×1,0`, *Sport* `×3,2`).
      3. **`PS4·SCÈNE` (LED Violette — `Share` court `< 260 ms` verrouillé ou `Share` maintenu `≥ 260 ms` momentané)** : caméra figée à 100 % ; Stick G + `L2/R2` = déplacement groupé `X/Y/Z` (`position` + `target`) des VP/Lumières sélectionnés ; Stick D = `lensShiftH/V` (ou `Pan/Tilt` pour une lumière de scène) ; `✕` = douche verticale `90°`, `□` = allumer/éteindre la sélection, `△` = miroir scénique `X = 0`, `○` = « Vue depuis le VP » (`lookThroughSelectedProjector`).
    - **Pavé tactile capacitif & Gyroscope `PS` (transversaux aux 3 couches)** : 1 doigt = pointage fin `Pan/Tilt` du projecteur actif (ou micro-orbite caméra sans VP) ; 2 doigts verticaux = gradateur Master `intensity` (ou exposition caméra sans VP) ; clic pavé = coupe-flux (Mute/Restore) du VP actif ; maintien `PS` = embrayage gyroscopique fin (`GCMotion` désactivé au repos) ; `Options` = carte d'aide HUD manette.
  - Vues standard : `'top'` (plan de sol / grill), `'front'` (vue face salle), `'left'` / `'right'`, `'iso'`.
  - Cadrage rapide : `Z` (réinitialiser), `⇧Z` (cadrer tout le modèle).
  - Contrôle optique : FOV vertical (10°…120°), focale équivalente 24×36 (5…135 mm), exposition HDR (EV −3…+3).

---

## 3. Moteur Optique de Vidéoprojection (`VideoProjector`)

SimpleSKP intègre un modèle optique physique précis permettant de simuler l'implantation de vidéoprojecteurs réels sur la scénographie.

### A. Paramètres Fondamentaux d'un Vidéoprojecteur

| Paramètre | Type / Unités | Description & Rôle Scénographique |
|---|---|---|
| **`position`** | `SIMD3<Float>` (m) | Coordonnées $(X, Y, Z)$ du centre optique de l'objectif dans la maquette (accroche pont, perche, sol). |
| **`target`** | `SIMD3<Float>` (m) | Point $(X, Y, Z)$ visé par l'axe optique central (centre écran, sol, praticable). |
| **`specID`** | `String` | Modèle optique du catalogue (résolution native, ratio de zoom, décentrement maximal). |
| **`throwRatio`** | `Float` | Rapport d'ouverture $D / L$ (distance de projection divisée par la largeur d'image). |
| **`lensShiftH`** | `Float` (−1.0…+1.0) | Décentrement optique horizontal en fraction de la largeur d'image (sans déformation trapézoïdale). |
| **`lensShiftV`** | `Float` (−1.0…+1.0) | Décentrement optique vertical en fraction de la hauteur d'image (décalage vers le haut ou le bas). |
| **`rollDegrees`** | `Float` (degrés) | Rotation autour de l'axe optique : `0°` (table), `180°` (accroche plafond/pont inversée), `±90°` (portrait). |
| **`panDegrees`** | `Float` (−180°…+180°) | Azimut horizontal (`0°` = plein lointain $+Y$, `90°` = cour $+X$, `−90°` = jardin $-X$). |
| **`tiltDegrees`** | `Float` (−89.5°…+89.5°) | Inclinaison verticale (`0°` = horizontal, `−90°` = plongée totale vers le sol, `+90°` = zénith). |
| **`pattern`** | Enum | Mire projetée : `testGrid` (grille de calage), `colorBars`, `whiteFrame`, ou `customImage`. |
| **`intensity`** | `Float` (0.0…3.0) | Multiplicateur de puissance lumineuse. |
| **`showsFrustum`**| `Bool` | Affichage 3D du volume pyramidal de projection et du boîtier du projecteur dans la scène. |

---

### B. Catalogue des Modèles Intégrés (`ProjectorCatalog`)

SimpleSKP intègre les spécifications exactes des projecteurs professionnels et fortes puissances utilisés par la compagnie :

1. **Epson EB-L1755U** *(Laser 3LCD WUXGA avec amélioration 4K, 15 000 lumens, châssis $58.6 \times 49.2 \times 21.1\text{ cm}$)* :
   - **Optique ELPLU03S (`epson-eb-l1755u-elplu03s`)** : Focale courte motorisée **0.48 – 0.57:1** (zoom 1.2x), Lens Shift motorisé $H \pm 10\%$, $V \pm 24\%$, 15 000 lm. Version actuelle compatible jusqu'à 20k lm.
   - **Optique ELPLU03 (`epson-eb-l1755u-elplu03`)** : Focale courte motorisée **0.48 – 0.57:1** (zoom 1.2x), Lens Shift motorisé $H \pm 10\%$, $V \pm 24\%$, 15 000 lm. Version d'origine (EOL).
2. **Panasonic PT-RQ32K** *(3-Chip DLP SOLID SHINE 4K+, $2560 \times 1600$, 32 000 lumens)* :
   - Avec **ET-D3LEW50 (`panasonic-pt-rq32k-et-d3lew50`)** : Focale fixe grand-angle **0.70:1**, $H \pm 15\%$, $V \pm 30\%$.
   - Avec **ET-D75LE30 (`panasonic-pt-rq32k-et-d75le30`)** : Zoom standard longue portée **2.40 – 4.70:1**, $H \pm 20\%$, $V \pm 55\%$ (Régie N4 La Seine Musicale).
3. **Optoma ZU920ST (`optoma-zu920st`)** *(Modèle de référence cie Adrien M)* :
   - WUXGA ($1920 \times 1200$, ratio 16:10), **9 800 lumens ANSI**.
   - Focale courte : **Throw Ratio 0.65 – 0.75:1** (zoom optique).
   - Lens Shift motorisé : **$H \pm 25\%$**, **$V \pm 55\%$**.
   - Dimensions châssis : $48.6 \times 43.3 \times 17.6\text{ cm}$.
4. **Optoma ZU920T (`optoma-zu920t`)** :
   - Focale standard : **Throw Ratio 1.25 – 2.00:1**, $H \pm 25\%$, $V \pm 55\%$, 9 800 lm.
5. **Optoma ZU725TST (`optoma-zu725tst`)** :
   - Focale courte : **0.65 – 0.75:1**, $H \pm 25\%$, $V \pm 55\%$, 7 500 lm.
6. **Optoma ZU606TSTE (`optoma-zu606tste`)** :
   - Focale fixe courte : **0.79:1**, offset vertical natif $V \pm 60\%$, 6 300 lm.
7. **Optoma ZH450ST (`optoma-zh450st`)** :
   - Ultra-compact Full HD 1080p ($1920 \times 1080$, 16:9), focale fixe **0.496:1**, offset $V \pm 66\%$, 4 200 lm.
8. **Optoma ZH406ST (`optoma-zh406st`)** :
   - Full HD 1080p, focale fixe **0.50:1**, offset $V \pm 65\%$, 4 200 lm.

---

### C. Formules & Règles Métier de Projection

1. **Distance de projection ($D$)** :
   $$D = \|\mathbf{target} - \mathbf{position}\|$$
2. **Dimensions de l'image au point visé** :
   $$\text{Largeur } L = \frac{D}{\text{throwRatio}}$$
   $$\text{Hauteur } H = \frac{L}{\text{aspectRatio}} \quad (\text{avec } 1.6 \text{ pour WUXGA, } 1.777 \text{ pour 16:9})$$
   $$\text{Diagonale } = \sqrt{L^2 + H^2}$$
3. **Déplacement du centre de projection par Lens Shift** :
   $$\Delta X = \text{lensShiftH} \times L \quad (\text{vers la droite ou la gauche sans trapèze})$$
   $$\Delta Y = \text{lensShiftV} \times H \quad (\text{vers le haut ou le bas})$$
4. **Atténuation par incidence de surface (Loi de Lambert)** :
   $$\text{Facteur de flux} = \max(0, \cos \theta)^{1.35} \quad \text{où } \cos \theta = \mathbf{n} \cdot \mathbf{ray}$$
   SimpleSKP simule en direct l'assombrissement sur les surfaces rasantes et l'étirement des pixels.
5. **Occlusion & Ombres portées** :
   Le viewport Metal calcule en temps réel les ombres créées par les praticables, piliers ou toiles tendues : les surfaces masquées à l'axe du projecteur n'affichent pas la mire.
6. **Éclairement photométrique en Lux ($E$, Lumens / m²)** :
   $$A(D) = \frac{D^2}{\text{throwRatio}^2 \times \text{aspectRatio}}$$
   $$\Phi_{\text{effectif}} = \Phi_{\text{lumens}} \times \text{intensity} \times \eta_{\text{lentille}}$$
   $$E(D) = \frac{\Phi_{\text{effectif}}}{A(D)} = \Phi_{\text{effectif}} \times \frac{\text{throwRatio}^2 \times \text{aspectRatio}}{D^2}$$
   - $E \propto 1/D^2$ : la lumière diminue avec le carré de la distance.
   - $E \propto \text{throwRatio}^2$ : un zoom serré (téléobjectif) concentre le flux sur une zone plus petite et produit un éclairement en lux beaucoup plus fort qu'un grand angle à la même distance.
7. **Luminance réfléchie en Nits ($L$, cd/m²) & Foot-Lamberts** :
   $$L = \frac{E \times \text{gain}}{\pi} \approx \frac{E}{3.1416}\text{ cd/m}^2\text{ (Nits)}$$
   $$\text{fL} = \frac{L}{3.426} \approx \frac{E \times \text{gain}}{10.764}$$
8. **Atténuation d'optique et vignettage ($\eta_{\text{lentille}}$)** :
   - Les objectifs zoom subissent une perte d'ouverture relative en fond de focale ($\approx 12\%$ de perte de flux au téléobjectif max par rapport au grand angle).
   - Vignettage périphérique modélisé dans le shader Metal ($\approx 85\%$ d'uniformité ANSI du centre vers les 4 coins).
9. **Simulation photométrique réaliste 3D, Soft-Edge & Carte de recouvrement** :
   - Mode activable à volonté (*Rendu 3D photométrique réaliste*, toggle dans l'inspecteur VP et route `/simpleskp/projectors/photometric`).
   - Règle la luminosité projetée dans la scène 3D pour refléter exactement les puissances comparées (ex: 4 200 lm vs 9 800 lm vs 32 000 lm) et l'assombrissement réaliste lorsque le projecteur est reculé.
   - Étalonnage de référence sélectionnable : `150 lx` (théâtre / pénombre), `250 lx` (standard plateau), `400 lx` (salle semi-éclairée), `600 lx` (forte ambiance).
   - **Définition surfacique (`mm/px` & `px/m`)**, **Soft-Edge Blending** (`blendLeft/Right/Top/Bottom`, `blendGamma`), **carte de recouvrement multi-VP (`0 / 1 / 2+`)** (`/simpleskp/projectors/heatmap`), **plans de coupe (`X/Y/Z`)** sur maillages et 3DGS, et **projection directe sur les 3D Gaussian Splats**.

---

## 4. Workflows de Placement & d'Ajustement

### A. Inspecteur Dédié & Multi-Sélection (Règle SimpleFamily G53bis)
- **Inspecteur latéral docké (`⌥⌘I`)** :
  L'interface de réglage des vidéoprojecteurs est désormais intégrée dans un panneau inspecteur latéral dédié (largeur ~356 pt) à droite de la fenêtre, sans jamais masquer le viewport 3D ni flotter par-dessus les frustums optiques.
  - Raccourci clavier : `⌥⌘I` (Présentation › Inspecteur vidéoprojecteur).
  - Bouton TopBar : icône `sidebar.right` ("Inspecteur VP").
- **Multi-sélection de projecteurs** :
  - Sélection multiple dans la barre latérale via `⌘-clic` (sélection discontinue) ou `⇧-clic` (sélection par plage).
  - Bouton « Tout » pour sélectionner l'ensemble des vidéoprojecteurs du projet en un clic.
  - Puces interactives (chips) dans l'inspecteur pour basculer rapidement la sélection d'un projecteur individuel.
  - Dans le viewport 3D Metal, tous les vidéoprojecteurs sélectionnés affichent simultanément leur boîte d'encombrement et leur frustum en surbrillance accentuée.

### B. Déplacement Groupé & Nudge Scénique Pas à Pas
- **Déplacement groupé en translation ($\Delta X, \Delta Y, \Delta Z$)** :
  Tout déplacement appliqué déplace à la fois la position et la cible de chaque projecteur sélectionné du même vecteur delta, préservant strictement l'écartement spatial et la visée relative du groupe.
- **Boutons de Nudge directionnels** :
  - Sélecteur de pas rapide : `0.05 m` (calage fin), `0.10 m`, `0.20 m`, `0.50 m`, `1.00 m` (perche/travée), `2.00 m`.
  - Axes scéniques :
    - Jardin / Cour : boutons `◀ Jardin (-X)` et `Cour (+X) ▶`
    - Face / Lointain : boutons `▼ Face (-Y)` et `Lointain (+Y) ▲`
    - Hauteur : boutons `▼ Sol (-Z)` et `Grill (+Z) ▲`
- **Actions de groupe simultanées** :
  - Allumer / Éteindre tout le groupe sélectionné.
  - Activer / masquer le volume de projection 3D (frustum).
  - Changer la mire de calage pour tout le groupe (ex: `Grille de test`, `Mire couleurs`, `Blanc plein`).
  - Duplication ou suppression groupée.

### C. Symétrie Scénique & Miroir (Axe Médian $X = 0$)
- **Duplication symétrique** :
  Crée instantanément une copie symétrique des projecteurs sélectionnés par rapport au centre du plateau ($X = 0$).
  - Position $X$ inversée (ex: Jardin $-4.0\text{ m} \to$ Cour $+4.0\text{ m}$).
  - Cible $X$ inversée.
  - Pan inversé ($\text{pan}' = -\text{pan}$) et lens shift horizontal inversé.
- **Miroir scénique** :
  Bascule directement les projecteurs sélectionnés de l'autre côté du plateau sans créer de copie.

### D. Positionner un Vidéoprojecteur
- **Depuis la caméra actuelle** :
  Placer la vue 3D à l'endroit approximatif souhaité, puis déclencher `moveSelectedProjectorToCamera()` pour y amener le projecteur, et `aimSelectedProjectorAtCameraTarget()` pour viser la même zone.
- **Par magnétisme (Snapping)** :
  Activer le mode pick position (`startPickingProjectorPosition()`) pour cliquer sur un point précis de la charpente ou du grill (snapping aux arêtes et sommets du décor).
- **Accroche inversée (Plafond / Pont)** :
  Définir `rollDegrees = 180` pour simuler le projecteur monté à l'envers sous une perche.

### E. Régler l'Optique & la Zone de Projection
- **Zoom / Throw Ratio** :
  Régler `throwRatio` pour que la largeur $L$ corresponde au cadre scénique souhaité sans dépasser les limites optiques du modèle (`minThrowRatio`…`maxThrowRatio`).
- **Décentrement (Lens Shift)** :
  Ajuster `lensShiftH` et `lensShiftV` pour remonter l'image au-dessus du sol ou l'écarter d'un obstacle sans incliner physiquement le projecteur (évite les déformations trapézoïdales et préserve le piqué).

### F. « Vue depuis le VP » (`lookThroughSelectedProjector`)
- Aligne instantanément la caméra du viewport sur l'œil du projecteur (position et axe optique exacts).
- **Utilité scénographique** :
  - Vérifier si un comédien ou un pendrillon coupe le faisceau.
  - Déceler les zones d'ombres derrière un élément de décor.
  - Valider le cadrage d'un tulle ou d'un cyclo depuis le point de montage réel.

### G. Séparation Stricte UI « Vidéoprojecteurs » vs « Lumières » & Rendu GPU 16 Slots Analytique RGB/RGBW
- **Rendu GPU unifié en coulisses (`VideoProjectorRenderer`, 16 slots simultanés en atlas $4 \times 4$ + texture de paramètres `sskp_projData` $32 \times 16$ `.rgba32Float`)** :
  - Les vidéoprojecteurs (`isStageLight == false`) et les lumières de scène (`isStageLight == true`) partagent la même technique de coordonnées de texture projectives, shadow-maps PCF $512 \times 512$, *Soft-Edge Blending*, carte de recouvrement multi-VP et rebond indirect GPU asynchrone dans le shader Metal, jusqu'à **16 projecteurs/lumières simultanés** (y compris projetés sur les **3D Gaussian Splats**).
  - **Zéro rastérisation CPU pour les lumières de scène (`isStageLight`)** : la forme optique du faisceau (découpe circulaire nette/floue `profileSpot` ou faisceau Wash cosinus `washPanel`), les 4 couteaux/volets (`shutterLeft/Right/Top/Bottom`), le focus (`edgeSoftness`) et le mélange colorimétrique **RGB / RGBW** (`effectiveBeamRGB` combinant les diodes `R`, `G`, `B` et la diode `W` dédiée `whiteChannel` à $4000\text{K}$) sont évalués **100 % analytiquement dans le fragment shader Metal** via les texels `18..20` de `sskp_projData` (`0` dessin `CGContext`, `0` upload de texture $640 \times 400$ lors des variations de couleur, couteaux, focus ou Art-Net à $60\text{–}120\text{ Hz}$).
  - **Mélange additif linéaire & roll-off filmique préservant la teinte** : toutes les projections (vidéo Syphon/NDI/mires + faisceaux lumineux RGB/RGBW + rebonds indirects) s'additionnent en espace linéaire (`sskp_totalProj += ... * _surface.diffuse.rgb`) avec une compression douce des hautes lumières (`sskp_peak > 1.15`) qui évite la saturation brutale des canaux lors de la superposition de plusieurs projecteurs.
- **Interface utilisateur strictement distincte (TopBar, Sidebar gauche & Inspecteur droit)** :
  - **Barre d'outils supérieure (`TopBar`)** : deux boutons séparés `VP (N)` et `Lumières (M)` ouvrant chacun directement la catégorie correspondante de l'inspecteur.
  - **Barre latérale gauche (`SidebarView`)** : deux sections distinctes `VIDÉOPROJECTEURS` et `LUMIÈRES` (avec pastille de couleur live, pourcentage de gradateur, menu d'ajout de fixtures et barre de navigation dans la conduite Millumin).
  - **Inspecteur latéral droit (`ProjectorInspectorView`)** :
    - Sélecteur de catégorie en tête (`Vidéoprojecteurs` vs `Lumières`).
    - En mode **Vidéoprojecteurs** : uniquement les modèles de vidéoprojecteurs (`ProjectorCatalog.videoProjectorSpecs`), le rapport de projection `:1`, le Lens Shift H/V, et les sources vidéo (Mires, Syphon, NDI).
    - En mode **Lumières** : uniquement les réglages d'éclairage scénique (aucun réglage Syphon/NDI ni Lens Shift) :
      1. **Conduite Lumière Millumin** (rappel des colonnes/cues importées avec boutons `◀` / `▶`).
      2. **Gradateur (Dimmer $0\dots250\%$) & Mélange Couleur RGB / RGBW** (présélections $2800\text{K}$, $3200\text{K}$, $4200\text{K}$, $5600\text{K}$, `RGB+W`, Ambre, Rouge, Vert, Bleu, Cyan, Magenta, ColorPicker et **4 curseurs indépendants `R`, `G`, `B`, `W`** $0\dots100\% / 0\dots255$ DMX + Réverbération).
      3. **Projecteur, Ouverture en degrés (`°`) & Couteaux / Volets** (`beamAngleDegrees`, Focus/Diffusion `edgeSoftness`, 4 couteaux/volets).
      4. **Position au Grill & Pointage 3D** (Nudge X/Y/Z, bouton **`Douche 90°`** pour pointer verticalement vers le sol, `Clic pos.`, `Clic cible`, `Voir axe`, Pan/Tilt/Roll).
      5. **Photométrie & Diamètre de tache (`Ø m`)**.
      6. **Patch DMX, Art-Net & Fixture OFL (`/Users/adrien/Library/Millumin/Light-fixtures`)** avec table détaillée des canaux DMX et valeurs Art-Net live (`0–255`).

### H. Simulation Photométrique Réaliste (Lux & Luminance)
- Atténuation physique réelle en $\frac{1}{d^2}$ (inverse du carré de la distance) calculée sur le GPU Metal.
- Calcul de l'éclairement en **Lux** ($\text{lx} = \frac{\text{Lumens}}{\text{Surface}}$), de la luminance en **cd/m²** (Nits) et en **Foot-Lamberts** (fL) sur surface diffusante lambertienne.
- Facteur d'obliquité de surface (loi du cosinus de Lambert).
- Étalonnage de niveau de référence commutable ($150, 250, 400, 600\text{ lx}$) pour reproduire fidèlement l'ambiance visuelle du plateau.

### I. Écoute Art-Net 4 Temps Réel (UDP 6454), Priorité Art-Net > OSC & Librairie OFL
- Récepteur Art-Net 4 natif écoutant sur le port UDP `6454` avec `SO_REUSEPORT` et `SO_REUSEADDR`, cohabitant sans conflit avec Millumin ou d'autres consoles lumières.
- **Priorité automatique Art-Net sur OSC** : dès que des paquets Art-Net sont reçus (dans les 2,5 dernières secondes), SimpleSKP ignore les messages OSC qui commandent les lumières afin d'éviter tout conflit.
- **Librairie Open Fixture Library (`OFLFixtureLibrary`)** :
  - Scan automatique de `/Users/adrien/Library/Millumin/Light-fixtures` et `/Applications/Millumin5.app/Contents/Resources/ofl_millumin`.
  - Classification sémantique automatique de chaque canal DMX (`DMXChannelRole` : `dimmer`, `red`, `green`, `blue`, `white`, `warmWhite`, `coldWhite`, `amber`, `uv`, `zoom`, `strobe`, etc.) en ignorant les canaux de fonction/courbe (`Dimmer Mod`, `Function`, `Segment Patterns`) pour ne jamais écraser le gradateur maître.

### J. Importation Directe des Lumières & de la Conduite depuis Millumin (`.millumin`)
- Parseur Swift natif (`MilluminImporter.parseProjectFull`) décodant l'archive `NSKeyedArchiver` des fichiers `.millumin` :
  - Récupère les `FCStageLight` du `controller.board` actif : nom, `fixtureIdentifier`, `modeName`, `dmxChannel`, position/rotation 3D, et ignore la couleur d'icône fluo par défaut de Millumin `(0.5501, 1.0, 0.1665)` pour préserver le blanc ou le mélange RGBW réel.
  - Résout la fixture OFL correspondante dans `/Users/adrien/Library/Millumin/Light-fixtures` (ex. `eurolite/led-ml-56-rgbw`, `varytec/hero-wash-300-fc`, `american-dj/ikon-profile`, `stairville/led-flood-panel-150`).
  - Extrait toutes les colonnes de la **Conduite Lumière (`[MilluminLightingCue]`)** depuis `FCBoardColumn` et `FCLightStateMedia` (`valuesPerLight` : `___Intensity`, `___Red`, `___Green`, `___Blue`, `___White`, `___Dimmer` et durées de transition) pour suivre la conduite pas à pas dans SimpleSKP.

### K. Enregistrement du Projet Scénique (`.sskp`)
- Un fichier `.sskp` (SimpleSKP Project) sauvegarde :
  - Le chemin relatif ou absolu vers la maquette `.skp` d'origine.
  - L'ensemble des vidéoprojecteurs et éclairages placés avec tous leurs réglages optiques fins (zoom, lens shift, couteaux, DMX).
  - Les poses de caméras, calques masqués, styles d'ombrage et réglages photométriques.
  - Raccourci : `⌘S` ou menu *Fichier › Enregistrer sous…*.

---

## 5. Outils MCP & API HTTP pour SimpleSKP (12 outils MCP)

Le serveur MCP `simpleskp-mcp` et l'API HTTP locale (`http://127.0.0.1:17950/v1`) exposent l'état et le contrôle complets :

| Commande MCP / Endpoint HTTP | Rôle |
|---|---|
| `simpleskp_state` (`GET /v1/state`) | État global : fichier ouvert, dimensions, caméra, signets, plan de coupe, calques, scènes, conduite Millumin et projecteurs/lumières (`surfaceDistance`, `pixelPitchMM`, `pixelsPerMeter`, soft-edge, DMX). |
| `simpleskp_help` (`GET /v1/help`) | Liste complète des routes HTTP, OSC et OSCQuery actives. |
| `simpleskp_open` (`POST /v1/open`) | Ouvrir un fichier `.skp`, `.dwg`, `.dxf`, `.glb`, `.gltf`, `.fbx`, `.dae`, `.obj`, `.ply`, `.splat`, `.spz`, `.sskp`. |
| `simpleskp_camera` (`POST /v1/camera`) | Cadrer la caméra (`standardView`, `position`, `target`, `yaw`/`pitch`, `fov`, `focal`, `exposure`, `eyeHeight`, `reset`, `zoomExtents`, `perspective`). |
| `simpleskp_scene` (`POST /v1/scene`) | Activer une scène SketchUp (`index`, `name`, `next`, `previous`, `slow: true`). |
| `simpleskp_layers` (`POST /v1/layers`) | Afficher/masquer/isoler (`solo`) des calques. |
| `simpleskp_rendering` (`POST /v1/rendering`) | Style, arêtes, ombres, qualité d'ombres, SSAO, soleil/ponctuel, grille, fond, simulation photométrique, `coverageHeatmap`, `syphonOutput`. |
| `simpleskp_projector` (`POST /v1/projector`) | Contrôle complet VP & Lumières (`add`, `remove`, `select`, `look_through`, `aim_down`, `mirror`, `duplicate_symmetric`, `compatible_lenses`, `position`, `target`, `throwRatio`, `lensShiftH/V`, `blendLeft/Right/Top/Bottom/Gamma`, `pattern`, `rgb`/`whiteChannel`, `beamAngleDegrees`, volets, DMX). |
| `simpleskp_millumin` (`POST /v1/millumin`) | Importer un fichier `.millumin` (`importPath`) ou rappeler une colonne de conduite (`cueIndex`, `next`, `previous`). |
| `simpleskp_section` (`POST /v1/section`) | Activer/régler le plan de coupe interactif (`enabled`, `axis: "x"\|"y"\|"z"`, `position`, `inverted`). |
| `simpleskp_techsheet` (`GET /v1/techsheet`) | Exporter la fiche technique tournée de tous les VP et lumières en Markdown (`format=markdown`) ou CSV (`format=csv`). |
| `simpleskp_snapshot` (`GET /v1/snapshot.png` / `POST /v1/pdf`) | Capture PNG haute définition ou export **PDF vectoriel** (avec frustums VP et cote `⌘D`) pour vérification visuelle. |
| `POST /v1/bookmark` & `POST /v1/project/save` | Gérer les signets caméra nommés (`add`/`select`/`remove`) et sauvegarder le projet `.sskp`. |

---

### L. Mire de Calage par Défaut (`testGrid`) avec Orientation & Nom Incorporé
- **Indicateur de haut (TOP)** :
  - Flèche chevron dorée pointant vers le haut de l'image au sommet du cadre ($y = 0$).
  - Onglet supérieur `▲ HAUT ▲` en haut du cadre.
  - Marqueur de pied `▼` sur la bordure basse pour une différenciation immédiate du haut et du bas quelle que soit la rotation (paysage, portrait `90°`, tête en bas `180°`).
- **Nom du projecteur incorporé dynamiquement** :
  - Cartouche élégant dans l'hémisphère supérieur de la mire affichant le nom du projecteur (ex: `▲ VP 1 — ZU920ST`).
  - Invalidation et régénération automatique de la tuile GPU dès que le nom ou les réglages du projecteur changent.
  - Permet d'identifier instantanément le projecteur émetteur directement sur les surfaces projetées de la maquette 3D.

---

## 6. Exemple d'Analyse Scénographique par l'Agent

Lorsqu'Adrien demande :  
*« Est-ce qu'un ZU920ST au pont face à 6 m de hauteur peut couvrir tout le cyclo de 8 m de large situé à 5,5 m de distance ? »*

L'agent procède ainsi :
1. Calcul du throw ratio requis : $\text{Ratio} = \frac{D}{L} = \frac{5.5}{8.0} = 0.6875$.
2. Vérification dans le catalogue : l'Optoma ZU920ST couvre **0.65 à 0.75:1**. $\implies$ **Couverture possible** en milieu de plage de zoom optique.
3. Calcul du décentrement vertical : la différence de hauteur entre le pont ($6\text{ m}$) et le centre du cyclo ($2.5\text{ m}$) est de $3.5\text{ m}$.
4. Vérification du Lens Shift maximal ($V \pm 55\%$) : la hauteur d'image pour $8\text{ m}$ en 16:10 est $H = 5.0\text{ m}$. Le décentrement max possible sans inclinaison est $0.55 \times 5.0 = 2.75\text{ m}$.
5. Recommandation : le décalage physique de $3.5\text{ m}$ nécessite une légère inclinaison mécanique (tilt vers le bas de $\approx 8^\circ$) combinée au lens shift vertical max pour éviter l'ombre du nez de scène.
6. Validation visuelle : prise de vue avec `simpleskp_snapshot` en mode grille de test (`testGrid`).
