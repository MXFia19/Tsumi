# Application PC, site web, TV LG et fabrication des versions

Cette partie couvre `common/`, `electron/`, `web/`, `webos/`, `capacitor/`, `.github/workflows/` et `package.json`. L'application iPhone (`ios-native/`) est un programme séparé, écrit en Swift, qui reprend les mêmes règles ; plusieurs fichiers de `common/` indiquent en commentaire leur équivalent iOS.

Document établi par lecture du code, sans lancer l'application. Les zones seulement survolées sont indiquées à la fin.

## Ce que cela fait pour l'utilisateur

- **Application Windows** : parcourir les anime, films et séries, les regarder avec des extensions, suivre sa progression sur AniList ou MyAnimeList, télécharger des épisodes, envoyer la vidéo vers un Chromecast ou un lecteur externe.
- **Bibliothèque films et séries** : statuts, notes, favoris et listes personnelles pour les titres TMDB, synchronisables avec Trakt, Simkl et MDBList.
- **Calendrier et alertes** : sorties d'épisodes, sorties de films, notifications.
- **Watch Together** : regarder à plusieurs, avec chat, réactions, voix et file d'attente.
- **Site web Watch Together** : rejoindre un salon depuis un navigateur, sans rien installer.
- **Application TV LG (webOS)** : prototype pilotable à la télécommande.

## Vue d'ensemble

| Dossier | Rôle |
|---|---|
| `common/` | Toute l'interface et la logique (Svelte). Partagé par le PC, la TV, l'ancien Android et, en partie, le site |
| `electron/` | Enveloppe PC : fenêtre, fichiers, téléchargements, proxy vidéo, comptes Trakt/Simkl/MDBList, mises à jour |
| `web/` | Site Watch Together. Réutilise le moteur de `common/routes/w2g` |
| `webos/` | Application TV LG : interface propre, pont vers `common/`, service réseau local |
| `capacitor/` | Ancienne version mobile par page web (Android, et un essai iOS), lancée à la main seulement |
| `.github/workflows/` | Fabrication automatique des versions |
| `docs/` | Site public : pages de retour de connexion, page Watch Together, source d'installation iOS |

Sur PC, deux programmes coopèrent :

1. le **processus principal** (`electron/src/main`), qui a accès à l'ordinateur ;
2. la **page** (`common/`), qui affiche l'interface.

Ils se parlent uniquement par une passerelle, `electron/src/preload/preload.js` côté PC et `common/modules/bridge.js` côté page. `common/modules/support.js` indique ce que chaque plateforme sait faire (téléchargement, Cast, Discord, etc.).

## Comment ça marche

### Démarrage

1. `electron/src/main/main.js` crée l'application ; `app.js` ouvre la fenêtre, démarre le proxy local et enregistre les liens `tsumi://`.
2. La page charge `common/main.js`, qui ouvre d'abord le cache du profil (`cache.js`), puis `App.svelte`.
3. Les réglages, listes, calendrier et extensions se chargent ; l'accueil s'affiche.
4. Si la page plante, elle est relancée, au plus 5 fois en 10 minutes.

### Lire un épisode

1. L'utilisateur choisit un épisode. `modals/extension/` interroge l'extension par défaut, ou propose les résultats.
2. L'extension répond en trois étapes : recherche du titre, liste des épisodes, lien vidéo.
3. Un épisode déjà téléchargé est lu depuis le disque.
4. `streaming.js` ouvre la vidéo. Les flux HLS utilisent hls.js ; le proxy local ajoute les en-têtes exigés par certains serveurs.
5. En cas d'erreur, le lecteur tente 3 reprises réseau et 2 reprises vidéo, puis propose « Retry » ou un autre serveur.
6. La lecture reprend 5 secondes avant la position enregistrée. Au-delà du seuil de fin, l'épisode repart du début.
7. La position est enregistrée toutes les 10 secondes. Au seuil de fin (85 % par défaut), l'épisode est marqué comme vu.

La qualité, la piste audio, les sous-titres, leur décalage et l'amplification du son sont retenus par série (200 séries au plus pour ces choix).

### Suivi de progression

1. `helper.js` envoie la mise à jour à AniList ou à MyAnimeList, selon le compte principal.
2. Les autres profils cochés pour la synchronisation reçoivent la même mise à jour.
3. En cas d'échec, elle va dans une file (`sync/listqueue.js`, `sync/pendingupdates.js`) : 10 essais, toutes les 10 minutes ou au retour du réseau.
4. `sync/session.js` signale aussi la lecture à Trakt, Simkl et MDBList.
5. Si l'option est active, la position de lecture est écrite dans la note de la liste, pour reprendre sur un autre appareil. Elle est retirée une fois l'épisode terminé.

Les listes AniList sont relues toutes les 15 minutes et les notifications toutes les 5 minutes.

### Bibliothèque films et séries

- Les titres TMDB sont enregistrés sur l'appareil, dans une base distincte (`library/store.js`).
- La progression est comptée d'un bout à l'autre des saisons.
- Les fiches sont vérifiées toutes les heures ; une série en cours est rafraîchie toutes les 12 h, une série terminée tous les 30 jours.
- Synchronisation avec Trakt, Simkl et MDBList : 40 s après le démarrage, puis toutes les 15 minutes, et 4 s après une modification.
- Seules les différences sont envoyées. Une disparition massive et suspecte côté service est ignorée, pour ne pas vider la bibliothèque.

### Calendrier et alertes

- Le calendrier des anime vient d'un dépôt GitHub public (AniSchedule). Un petit fichier de versions est vérifié toutes les 5 minutes, et les flux ne sont relus que s'ils ont changé.
- Les séries occidentales viennent de TMDB et de TVmaze.
- Les alertes de films sont vérifiées 20 s après le lancement, puis toutes les 6 heures.

### Téléchargements

1. La page demande à l'extension un lien récent, puis l'envoie au processus principal.
2. `downloads/manager.js` gère la file : 1 à 5 téléchargements simultanés (2 par défaut).
3. Un flux HLS est récupéré par morceaux, 4 à la fois, avec reprise possible.
4. En cas d'échec, l'application fait 2 nouveaux essais avec un lien frais et peut changer de serveur. Un téléchargement bloqué 60 s est considéré en échec. Sans réseau, la file attend.
5. Jusqu'à 12 sous-titres sont enregistrés, mais une seule piste audio.

Les contenus protégés (DRM), les flux DASH et les torrents sont refusés.

### Extensions

Quatre types sont reconnus :

| Type | Fonctionnement | Fichiers |
|---|---|---|
| Module Sora | Script exécuté dans un espace isolé, 30 s au plus | `extension.js`, `sandbox/`, `sora/` |
| Addon Stremio | Simples requêtes web, 45 s au plus | `stremio.js` |
| Extension Seanime | Script isolé | `providers/seanime.js` |
| Dépôt Nuvio | Plusieurs scripts isolés | `providers/nuvio.js` |

Avant l'installation, une fenêtre montre les sites contactés. Un module ne peut pas atteindre le réseau local de l'utilisateur, sauf s'il en provient lui-même.

### Watch Together

1. Un salon a un code de 16 caractères. Les membres se trouvent grâce à trois serveurs de rendez-vous publics (trackers WebTorrent), puis se parlent directement (WebRTC).
2. Un hôte peut garder le contrôle de la lecture ou le laisser à tous.
3. Les applications se recalent quand l'écart dépasse 2 s.
4. Chaque membre lit l'épisode avec ses propres extensions.
5. Le site n'a pas d'extension : il reçoit le lien de l'épisode d'un membre ou, à défaut, l'image et le son de son lecteur PC (4 spectateurs au plus par membre). Si le lien ne démarre pas en 15 s, il passe à l'image du membre.
6. Les liens sensibles ne sont jamais donnés au site : addons Stremio, clés de compte, cookies, fichiers téléchargés, torrents.

Le format des messages est décrit dans `common/routes/w2g/PROTOCOL.md`.

### Chromecast et lecteur externe

- `cast/mdns.js` cherche les appareils ; `cast/proxy.js` leur sert la vidéo sur le réseau local. Le lecteur devient alors une télécommande.
- Le lecteur externe (mpv, VLC, autres) doit être choisi dans la fenêtre du système : la page ne peut pas faire lancer un autre programme. À la fermeture, la position revient dans Tsumi, exacte avec mpv et estimée avec les autres.

### Liens tsumi://

Ils servent aux retours de connexion (AniList, MyAnimeList, Trakt, MDBList) et à ouvrir un anime, une série, une recherche, le calendrier, un salon, les nouveautés ou la mise à jour.

### TV LG (webOS)

- `webos/src/tv` remplace l'interface PC : accueil, recherche, fiche, calendrier, liste, réglages, Watch Together.
- `webos/src/main` remplace Electron. Un petit service sur la TV (`webos/service/service.js`) fait le travail de proxy.
- La connexion AniList passe par un QR code à scanner. Le service de connexion utilisé est celui de Sora TV : AniList demande donc d'autoriser « Sora TV ».

## Fichiers et rôles

### Processus principal PC (`electron/src/main`)

| Fichier | Rôle |
|---|---|
| `main.js`, `app.js` | Démarrage, fenêtre, commandes reçues de la page, fermeture |
| `store.js`, `secretFile.js` | Petits réglages du PC, secrets chiffrés |
| `security.js` | Règles de sécurité des pages et des liens |
| `streamProxy.js`, `proxyUpstream.js` | Proxy local pour la vidéo et les requêtes des extensions |
| `downloads/` | File, HLS, noms de fichiers, lecture des fichiers locaux |
| `cast/` | Recherche des appareils, protocole Chromecast, proxy du réseau local |
| `trakt.js`, `traktAuth.js`, `simkl.js`, `mdblist.js`, `deviceAuth.js` | Connexion et requêtes des services de suivi |
| `externalPlayer.js`, `externalPlayerArgs.js` | Lecteur externe |
| `updater.js` | Mises à jour depuis GitHub |
| `discord.js`, `discordSdk.js`, `discordSocial.js` | Statut et fonctions Discord |
| `protocol.js`, `dialog.js`, `contextMenu.js`, `debugger.js`, `voice.js`, `youtube.js`, `yearReview.js` | Liens, fenêtres, menus, journaux, micro, bandes-annonces, image du bilan |

### Logique partagée (`common/modules`)

| Fichier ou dossier | Rôle |
|---|---|
| `cache.js`, `cachepolicy.js` | Base locale de chaque profil, durée de vie des données |
| `settings.js`, `settingsexport.js`, `settingsimport.js` | Réglages, comptes, export et import |
| `anilist.js`, `myanimelist.js`, `helper.js`, `auth/` | Comptes anime et choix du bon service |
| `tmdb.js`, `animemap.js` | Films et séries, correspondance des identifiants anime |
| `episodes.js`, `anime/` | Titres d'épisodes, position, calendrier, reconnaissance des titres |
| `sync/` | Position entre appareils, files d'attente, envois aux services |
| `library/` | Bibliothèque films et séries |
| `sections.js`, `homesections.js`, `foryou/` | Rangées de l'accueil et suggestions |
| `search/`, `people/` | Pertinence des recherches, acteurs et équipes |
| `schedule/`, `moviealerts.js` | Calendrier et alertes de films |
| `extension.js`, `extensionUtils.js`, `sandbox/`, `sora/`, `providers/`, `stremio.js` | Extensions |
| `streaming.js`, `cast.js`, `playerstate.js`, `audiotracks.js`, `sleeptimer.js`, `holdspeed.js` | Lecture |
| `subtitles.js`, `subconvert.js`, `vtt.js`, `onlinesubs/`, `introdb/` | Sous-titres et passages à sauter |
| `downloads/` | Côté page des téléchargements |
| `networking.js`, `requesterror.js` | Détection hors ligne et messages d'erreur |
| `spoilers.js`, `yearreview/` | Protection contre les spoilers, bilan de l'année |

### Écrans (`common/routes`, `common/modals`, `common/components`)

| Dossier | Rôle |
|---|---|
| `routes/home`, `search`, `catalogs`, `library`, `downloads` | Accueil, recherche, catalogues, bibliothèque, téléchargements |
| `routes/SchedulePage.svelte` | Calendrier |
| `routes/player/PlayerPage.svelte` | Lecteur (4 400 lignes, le plus gros fichier d'interface) |
| `routes/w2g/components/w2g.js` | Moteur Watch Together ; `sync.js`, `voice.js`, `relay.js` et `links.js` l'entourent |
| `routes/settings/tabs` | Réglages : interface, lecteur, extensions, services, notifications, social, application |
| `modals/details`, `modals/extension` | Fiche d'un titre, choix de l'extension et du serveur |
| `components/` | Cartes, bannière, menus, profils, note, bouton de téléchargement |

### Fabrication (`.github/workflows`)

| Fichier | Déclenchement | Résultat |
|---|---|---|
| `main.yml` | Envoi sur `main` | Tests, contrôle des versions, installateur Windows |
| `release.yml` | Étiquette de version | Installateur Windows et IPA, publication GitHub, mise à jour de `docs/source.json` |
| `ios-native.yml` | Changement dans `ios-native/`, à la main ou depuis `release.yml` | IPA non signée |
| `ios.yml`, `android.yml` | À la main | Anciennes versions mobiles |
| `issues.yml` | Tickets GitHub | Étiquettes |

Le numéro de version doit être le même dans `electron/package.json` et `ios-native/project.yml` : `main.yml` le vérifie. Les tests sont les fichiers `*.test.mjs`, de simples scripts Node.

## Données conservées et emplacement

| Donnée | Emplacement |
|---|---|
| Comptes AniList et MyAnimeList, profils, progression faite hors ligne | `localStorage` de la page |
| Réglages, historique, notifications, listes, fiches, réponses en cache | IndexedDB, une base par profil (`default` sans compte) |
| Bibliothèque films et séries | IndexedDB `tsumi-library`, commune à tous les profils |
| Fenêtre, plantages, chemin du lecteur externe | `persist.json`, dossier de données de l'application |
| File de téléchargement | `downloads.json` et sa copie `.bak` |
| Comptes Trakt, Simkl, MDBList | Fichiers chiffrés par le système |
| Vidéos | `Vidéos/Tsumi/<titre>/<épisode>/`, dossier modifiable |
| Journal | Fichier de 10 Mo au plus, secrets masqués |

À savoir :

- Le cache est écrit par lots, 10 s après le lancement puis toutes les 1,5 s environ.
- « Reset caches » ne touche pas à la bibliothèque films et séries. Elle s'exporte en JSON dans Réglages > Trackers.
- Si le système ne sait pas chiffrer, les comptes Trakt, Simkl et MDBList ne durent que le temps de la session.
- Sur TV, ces secrets restent dans le stockage de l'application, sans chiffrement.
- Watch Together ne passe par aucun serveur de Tsumi ; les autres membres, connectés directement, peuvent voir l'adresse IP.

## Services externes appelés

| Service | Usage |
|---|---|
| AniList, MyAnimeList | Comptes, listes, fiches anime |
| Trakt, Simkl, MDBList | Suivi des films et séries |
| TMDB, TVDB, TVmaze | Fiches, images, identifiants, horaires |
| animap (secours : listes Fribb), ani.zip | Correspondance des identifiants et épisodes |
| Jikan, Kitsu | Titres d'épisodes, épisodes hors histoire |
| AniSchedule (GitHub) | Calendrier et derniers épisodes |
| AniSkip, TheIntroDB | Passages à sauter |
| subs.wing.st | Sous-titres en ligne |
| trace.moe | Recherche par image |
| YouTube, Discord | Bandes-annonces, statut |
| jsDelivr | hls.js, version fixée et vérifiée |
| GitHub, Cloudflare | Mises à jour, test de connexion |
| Trackers WebTorrent | Mise en relation des salons |
| Sites des extensions | Selon les extensions installées |

## Réglages qui agissent sur cette partie

- **Extensions** : liste, activation, extension par défaut, liaison des résultats à AniList / TMDB.
- **Lecteur** : seuil et marquage automatique, langue audio, lecteur externe, sous-titres.
- **Téléchargements** : `downloadFolder`, `downloadMaxConcurrent`, `downloadQuality` (maximum, 1080, 720, 480, 360, minimum).
- **Trackers** : `traktLibrary`, `simklLibrary`, `mdblistLibrary`, `syncPlaybackPosition`, export et import de la bibliothèque.
- **Interface** : `homeSections` (rangées, ordre, formats), protection contre les spoilers, préférence pour les doublages.
- **Social** : `w2gAutoSync`, `w2gWatchOnMyOwn`, `w2gRelay` (partage avec le site), serveur TURN, voix, Discord.
- **Notifications** : types de messages, sorties, alertes de films.

## Limites connues

Limites voulues :

- Pas de torrent, de DRM ni de DASH en téléchargement ; une seule piste audio par fichier.
- La bibliothèque films et séries est partagée par tous les profils du PC.
- Sur TV : prototype, sans MyAnimeList, Trakt, téléchargement ni Cast ; micro absent. Une extension trop récente peut échouer sur un ancien téléviseur.
- Sur le site : aucune vidéo si aucun membre ne regarde depuis l'application ; pas de serveur TURN, donc certains réseaux d'entreprise bloquent la connexion.
- L'ancien Android ne reçoit pas les nouveautés PC (téléchargement, Cast, lecteur externe). Son adresse de mise à jour vise le dépôt d'origine, pas celui de Tsumi.
- Les écarts entre iPhone et PC sont suivis dans `ios-native/PARITY/`.

## Pour un développeur qui arrive

1. Lire `common/modules/support.js`, puis `bridge.js` et `electron/src/preload/preload.js` : la frontière entre page et système.
2. Suivre un épisode : `modals/extension/`, `streaming.js`, `PlayerPage.svelte`, `anime/animeprogress.js`, `helper.js`.
3. Une règle partagée avec l'iPhone se change des deux côtés ; l'équivalent Swift est souvent cité en tête de fichier.
4. Les noms de rangées servent d'identifiants dans `homeSections` : en renommer une oblige à chercher tous ses usages.
5. Ne pas modifier à la main les fichiers générés de `common/modules/providers/runtime` (`sucrase.js`, `cryptojs.js`).

## Étendue de la lecture

- **Lus en entier** : la plus grande partie d'`electron/src/main` et les principaux modules de `common/modules` (comptes, cache, suivi, bibliothèque, calendrier, extensions, lecture, téléchargements), le service webOS, `release.yml`.
- **Lus en partie** : le lecteur, le moteur Watch Together, Stremio, l'accueil, la recherche, `capacitor/`, les autres workflows. Le site et l'interface TV sont décrits surtout d'après leur README.
- **Non lus** (décrits d'après leurs en-têtes) : la plupart des composants visuels, les moteurs Seanime et Nuvio, l'espace isolé des extensions, la voix et le relais vidéo, les sous-titres, le bilan de l'année, les fonctions sociales Discord.
