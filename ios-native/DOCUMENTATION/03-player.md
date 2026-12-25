# Lecteur vidéo (`ios-native/Tsumi/Player`)

## 1. À quoi sert cette partie

C'est l'écran qui lit les épisodes et les films. Pour l'utilisateur, il offre :

- la lecture en plein écran paysage de flux HLS ou MP4, ou d'un épisode téléchargé ;
- la reprise là où l'on s'était arrêté, avec une carte « Resumed at… » et le choix de repartir du début ;
- le changement de serveur, de piste audio, de sous-titres et de vitesse ;
- les sous-titres du flux, un fichier local (Fichiers, glisser-déposer), du texte collé, ou une recherche en ligne ;
- le saut des génériques et récapitulatifs, manuel ou automatique ;
- l'épisode suivant automatique, avec une carte « Up Next » pendant le générique de fin ;
- l'accélération tant que l'on garde le doigt appuyé, et la minuterie de sommeil ;
- un mini-lecteur dans l'app, l'image dans l'image (PiP), AirPlay et les commandes de l'écran verrouillé ;
- la mise à jour de la liste quand l'épisode est assez regardé ;
- la lecture synchronisée avec un salon Watch Together.

Le lecteur ne cherche pas lui-même les vidéos : la partie « Extensions » trouve les flux, puis `UI/Shell/ShellPlayback.swift` crée le lecteur et le branche au reste de l'app.

## 2. Comment ça marche

### 2.1 Les pièces principales

| Pièce | Rôle |
|---|---|
| `PlaybackSession` | Ce qu'il faut lire : titre, épisode, serveurs, sous-titre fourni, position de reprise |
| `PlayerController` | Le cerveau : possède l'`AVPlayer` d'Apple et tout l'état de lecture |
| `PlayerView` | L'écran plein écran : vidéo, sous-titres, commandes, gestes, clavier |
| `PlayerPresentation` | Garde le lecteur actif et dit s'il est en plein écran ou réduit |

Le contrôleur ne connaît presque pas le reste de l'app. Il expose des « crochets » (`loadEpisode`, `onProgress`, `onAutocomplete`, `onClose`, `onSyncAction`…) que `ShellPlayback.wire` remplit. Un seul lecteur existe à la fois : en présenter un nouveau ferme le précédent.

### 2.2 Ouverture d'un épisode

1. `ShellPlayback.start` reçoit le flux trouvé, ferme les fenêtres ouvertes et attend la liste des épisodes au plus environ 1,2 s. Si elle arrive plus tard, elle est ajoutée au lecteur.
2. La `PlaybackSession` est créée avec la position enregistrée, les en-têtes du flux et les indications « filler » ou « récapitulatif » connues.
3. `PlayerView` apparaît, verrouille l'orientation en paysage et appelle `startIfNeeded()`. Celui-ci active le son, les commandes de l'écran verrouillé, le PiP et la minuterie.
4. `begin(_:)` remet à zéro tout ce qui dépend de l'épisode, puis `loadServer(_:)` charge le serveur choisi, avec les en-têtes HTTP demandés par la source.
5. Quand la vidéo est prête (`handleReady`), le lecteur charge les pistes, applique la reprise, cherche les chapitres et décide de la lecture automatique.

### 2.3 Reprise

- Une position de moins de 10 s est ignorée.
- Sinon la lecture reprend 5 s avant la position enregistrée.
- Si la position dépasse le seuil « épisode vu » (borné entre 50 % et 97 %), l'épisode repart du début.
- La carte « Resumed at… » reste 10 s. Elle n'apparaît pas dans un salon Watch Together.
- Si un autre appareil est allé plus loin, une carte « Resume at… (from …) » s'affiche 15 s. Son contenu vient de `PlaybackSyncService`.

### 2.4 Épisodes « filler » et récapitulatifs

Avant de lancer la lecture, le lecteur vérifie si l'épisode est marqué ainsi : d'abord dans la liste d'épisodes, sinon par Jikan. Si oui, il demande s'il faut le passer. L'attente est limitée à 3 s ; au-delà, la lecture démarre.

### 2.5 Pannes et serveurs

- Si un serveur échoue avant d'avoir démarré, le lecteur essaie seul les serveurs pas encore tentés.
- Si tous échouent, ou si la panne survient en cours de lecture, un écran d'erreur propose « Reload », « Try Next Server » et « Close ».
- Un changement de serveur garde la position et relance la lecture.
- Chaque chargement porte un numéro (`itemGeneration`, `episodeGeneration`) : une réponse tardive d'un ancien chargement est ignorée.

### 2.6 Progression et épisode vu

- La position est envoyée toutes les 10 s pendant la lecture, et aussi en pause, après un saut, au passage en arrière-plan, au changement d'épisode et à la fermeture.
- Quand le seuil réglé est atteint (85 % par défaut), l'épisode est compté comme vu une seule fois. Il l'est aussi quand on passe le générique de fin vers l'épisode suivant. `DownloadProgressQueue` envoie la mise à jour, ou la garde si l'appareil est hors ligne.

### 2.7 Chapitres, génériques et épisode suivant

1. Les chapitres du fichier vidéo sont utilisés s'il y en a.
2. Sinon, pour un anime ayant un identifiant MyAnimeList, le lecteur demande à AniSkip.
3. Si rien n'est trouvé, il demande à TheIntroDB (animes, séries, films).

Les noms reconnus (Intro, Opening, Outro, Ending, Credits, Preview, Recap) donnent un bouton « Skip … », visible avec les commandes. Un chapitre de plus de 3 min n'est pas proposé ; la limite est de 20 min pour TheIntroDB. Sans chapitre, « Skip Intro/90s » saute de 85 s, ou va à 1:30 en tout début de vidéo.

La carte « Up Next » apparaît dans les derniers chapitres de fin, si la lecture automatique est active. Son décompte dure 10 s de lecture. « Cancel » laisse défiler le générique, mais l'épisode suivant démarre quand même à la fin de la vidéo si « Autoplay Next Episode » est actif.

Pour l'épisode suivant ou précédent, `loadEpisode` cherche dans cet ordre : l'épisode téléchargé, le même résultat de recherche que l'épisode en cours, puis la recherche normale dans les extensions.

### 2.8 Audio

L'ordre de choix de la piste est : celle choisie auparavant pour ce titre, la langue audio préférée, le japonais, puis la piste par défaut du flux. Un choix fait dans le menu est mémorisé pour le titre.

### 2.9 Sous-titres

- **Intégrés au flux** : dessinés par iOS.
- **Externes** : lus par `PlayerSubtitleParser` (SRT, WebVTT, ASS/SSA, MicroDVD) et dessinés par l'app. Les ASS gardent positions, couleurs, contours, fondus et rotations simples.
- **Enregistrés avec un téléchargement** : tous apparaissent dans le menu, même sans internet.
- **En ligne** : l'app cherche à partir du titre TMDB, regroupe par langue, puis télécharge le fichier choisi.
- **Automatiques en ligne** : si l'option est active et que la vidéo n'a aucun sous-titre, le premier SRT de la langue préférée est ajouté environ 4 s après le démarrage. Cela n'a pas lieu si l'utilisateur avait mis « OFF » pour ce titre.

La piste choisie est mémorisée par titre. À défaut, l'app prend la langue préférée, puis l'anglais, puis la première piste. Le décalage est réglable par pas de 0,1 ou 0,5 s et mémorisé par titre. Il n'agit que sur les sous-titres externes ; une valeur positive les affiche plus tôt.

**Apparence** (Settings > Player > Subtitle Appearance) : taille, couleur, fond et hauteur, avec un aperçu. La taille se change aussi dans le menu des sous-titres du lecteur. Les sous-titres ASS gardent leur style, sauf si « Also for Styled Subtitles » est activé ; les textes placés sur l'image ne changent jamais.

**Qualité** (Settings > Player > Streaming Quality, ou menu « … » du lecteur) : une limite en Wi-Fi et une autre en données mobiles. Elle n'agit que sur les flux HLS qui proposent plusieurs qualités.

### 2.10 Quitter l'app, PiP et mini-lecteur

| Situation | Comportement |
|---|---|
| « Pause On Lost Focus » actif (défaut) | La vidéo se met en pause, puis repart au retour |
| Réglage désactivé | Le son continue en arrière-plan |
| PiP ou AirPlay en cours | La lecture continue |
| « Auto Picture in Picture » actif | Une fenêtre flottante s'ouvre en quittant l'app |
| Bouton réduire | La même vidéo passe dans un mini-lecteur que l'on glisse dans un coin |
| Appel ou alarme | Pause, puis reprise si iOS l'autorise |

Fermer la fenêtre PiP quand le lecteur est réduit ramène la vidéo dans le mini-lecteur.

### 2.11 Minuterie de sommeil

Elle propose 15, 30, 45, 60 ou 90 min, ou la fin de l'épisode. Pendant la dernière minute, une carte offre 15 min de plus ou l'arrêt de la minuterie. Une fois la lecture arrêtée, seul l'utilisateur peut la relancer. La minuterie elle-même se trouve dans `Services/SleepTimer.swift`.

### 2.12 Watch Together

- Les lectures, pauses et sauts faits par l'utilisateur sont envoyés au salon par `onSyncAction`.
- Un état reçu passe par `applyRemoteState` et n'est pas renvoyé, pour éviter les boucles.
- Dans un salon, l'épisode suivant ne part pas seul et la carte « Up Next » du lecteur n'apparaît pas.
- L'accélération par appui long est coupée quand on suit le salon.

### 2.13 Gestes et clavier

| Geste | Effet |
|---|---|
| Toucher | Affiche ou cache les commandes (elles se cachent après 3 s de lecture) |
| Double toucher à gauche / à droite | Recule / avance de la durée réglée |
| Appui long | Accélère tant que le doigt reste posé |
| Pincer | Remplit l'écran ou montre l'image entière |
| Glisser vers le haut ou le bas, à gauche | Luminosité (la tienne revient en quittant le lecteur) |
| Glisser vers le haut ou le bas, à droite | Volume de l'iPhone |
| Cadenas, en haut | Bloque l'écran. Toucher l'écran, puis « Unlock », pour le débloquer |

Avec un clavier : Espace (lecture), flèches (saut et volume), N / B (épisode suivant / précédent), S (saut), C (sous-titres), M (muet), P (PiP), W (cadrage), I (statistiques), O (détails), H (épisodes), X (capture), `[` `]` `\` (vitesse), `` ` `` (aide).

## 3. Fichiers

| Fichier | Rôle |
|---|---|
| `PlayerController.swift` | Toute la logique : chargement, serveurs, sauts, pistes, progression, épisodes, arrière-plan, PiP, captures, statistiques |
| `PlayerView.swift` | Écran plein écran, superposition des couches, gestes, clavier |
| `PlayerControls.swift` | Barres du haut et du bas, menus, barre de progression et ses aperçus |
| `PlayerOverlays.swift` | Sous-titres simples, question filler, carte « Up Next », erreurs, messages, statistiques, aide clavier, réglage du décalage |
| `PlayerModels.swift` | Types échangés avec l'app, préférences du lecteur, format des durées, correspondance des langues, lecteurs externes |
| `PlayerChapters.swift` | Chapitres du fichier, AniSkip, règles de saut, recherche filler / récapitulatif |
| `PlayerIntroDB.swift` | Temps de saut de TheIntroDB et choix du bon numéro d'épisode |
| `PlayerSubtitles.swift` | Lecture des formats de sous-titres et modèle ASS |
| `PlayerSubtitleStyle.swift` | Apparence des sous-titres, limite de qualité |
| `PlayerSubtitleRender.swift` | Dessin des sous-titres ASS à l'écran et incrustation dans les captures |
| `PlayerOnlineSubtitles.swift` | Recherche, téléchargement et choix automatique des sous-titres en ligne, avec leur écran |
| `PlayerEpisodeListSheet.swift` | Liste des épisodes, filtre, protection anti-spoiler, alerte si l'on saute des épisodes |
| `PlayerResumeOfferView.swift` | Cartes de reprise, pour cet appareil ou un autre |
| `PlayerHoldSpeed.swift` | Accélération par appui long ou touche Espace |
| `PlayerLevels.swift` | Luminosité et volume en glissant le doigt, verrouillage de l'écran |
| `PlayerSleep.swift` | Menu et carte de la minuterie de sommeil |
| `PlayerMiniPlayer.swift` | Mini-lecteur flottant |
| `PlayerPresentation.swift` | Lecteur actif, plein écran ou réduit |
| `PlayerSystem.swift` | Surface vidéo, AirPlay, PiP, écran verrouillé, orientation, session audio |

## 4. Données conservées

### UserDefaults (préférences propres au lecteur)

| Clé | Contenu |
|---|---|
| `tsumi.player.autoPictureInPicture` | PiP automatique (désactivé par défaut) |
| `tsumi.player.lastSubtitle` | Dernier sous-titre choisi par titre, ou « OFF » |
| `tsumi.player.lastAudio` | Dernière piste audio choisie par titre (nom et langue) |
| `tsumi.player.playbackRate` | Vitesse de lecture, si différente de 1 |
| `tsumi.player.miniPlayerCorner` | Coin du mini-lecteur |
| `tsumi.player.subtitleOffset` | Décalage des sous-titres par titre (200 titres au plus) |
| `tsumi.player.chapterSource` | Ancienne clé, seulement effacée lors d'une réinitialisation |

La réinitialisation des réglages efface toutes ces clés sauf le coin du mini-lecteur. Celle de l'historique efface les choix de sous-titres et d'audio ainsi que les décalages. Ces clés sont liées au titre, pas au profil.

### Fichier

Les positions de lecture sont écrites par `AnimeProgressService` dans `tsumi-anime-progress.json` (dossier Application Support, 2000 entrées au plus).

### En mémoire seulement

- Résultats de recherche de sous-titres : 1 h par épisode.
- Fichiers de sous-titres téléchargés : 20.
- Réponses de TheIntroDB : 50.
- Miniatures de la barre de progression pour les flux HLS : 240, une par tranche de 6 s.

Cette partie n'écrit rien dans le trousseau (Keychain) ni dans une base de données. Les adresses de flux passent par le journal de l'app, dont `Core/AppLog.swift` masque les parties sensibles.

## 5. Services extérieurs appelés

| Service | Usage |
|---|---|
| Serveurs vidéo des extensions | Flux, sous-titres fournis |
| AniSkip (`api.aniskip.com`) | Génériques et récapitulatifs des animes |
| TheIntroDB (`api.theintrodb.org`) | Génériques, récapitulatifs, aperçus |
| `subs.wing.st` | Sous-titres en ligne |
| Jikan, ani.zip, TMDB | Filler et numérotation des épisodes, via les services de l'app |
| VLC et Infuse | Reçoivent l'adresse de la vidéo si l'utilisateur le demande |

## 6. Réglages qui agissent sur le lecteur

| Réglage | Clé | Défaut |
|---|---|---|
| Autoplay Next Episode | `playerAutoplay` | activé |
| Pause On Lost Focus | `playerPause` | activé |
| Durée d'un saut | `playerSeek` | 2 s |
| Auto-Skip Intro/Outro | `playerSkip` | désactivé |
| Hold to Speed Up | `playerHoldSpeedUp` | activé |
| Hold Speed | `playerHoldSpeed` | 2× (1,5, 2 ou 3) |
| Marquer comme vu automatiquement | `playerAutocomplete` | activé |
| Seuil « vu » | `playerAutocompleteThreshold` | 85 % |
| Langue des sous-titres | `subtitleLanguage` | anglais |
| Langue audio | `audioLanguage` | japonais |
| Automatic Online Subtitles | `onlineSubtitlesAuto` | désactivé |
| Volume du lecteur | `volume` | 100 % |
| Auto Picture in Picture | `tsumi.player.autoPictureInPicture` | désactivé |

La langue du titre et la protection anti-spoiler, réglées ailleurs, changent aussi l'affichage.

## 7. Limites connues

- iOS ne lit pas les fichiers MKV avec ce lecteur, et choisit lui-même la qualité d'un flux HLS, sous la limite réglée.
- Le décalage ne s'applique pas aux sous-titres intégrés, et ceux-ci n'apparaissent pas dans les captures.
- Les animations ASS avancées (karaoké, `\t`, découpes, flou, dessins) ne sont pas rendues.
- Les aperçus de la barre d'un flux HLS n'existent que pour les passages déjà lus.
- VLC et Infuse ne reçoivent pas les en-têtes du flux : certaines sources peuvent donc y échouer, et un épisode téléchargé ne peut pas y être ouvert. Ils ne renvoient pas non plus la position.
- Le volume de l'app ne dépasse pas 100 % et n'a pas de curseur à l'écran.
- Les raccourcis clavier ne sont pas modifiables.
- Un résultat de module Sora lu tel quel n'a ni épisode suivant automatique, ni génériques en ligne, ni sous-titres en ligne, ni mise à jour de liste.

## 8. Repères pour un développeur

- Commencer par `PlayerController.begin`, `loadServer`, `handleReady` et `handleTick` : ces quatre fonctions portent l'essentiel du cycle de lecture.
- Tout nouvel état propre à un épisode doit être remis à zéro dans `begin`. S'il dépend du serveur, `tearDownItem` est l'endroit à regarder.
- Après chaque `await`, vérifier `episodeGeneration` ou `itemGeneration` et `isClosed`.
- Les menus sont isolés dans `PlayerMenuButtons`, car la barre se redessine dix fois par seconde et ferait perdre leur défilement.
- La comparaison détaillée avec la version PC est dans `ios-native/PARITY/player.md`.
