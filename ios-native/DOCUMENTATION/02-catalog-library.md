# Catalogue, bibliothèque, notifications et widgets

Cette partie fournit presque tout ce que l'application affiche en dehors du lecteur : les rangées de l'accueil, la recherche, les fiches, le calendrier des sorties, « My Lists » (films et séries), les suggestions, le bilan de l'année, les notifications, les widgets et le compte à rebours de l'écran verrouillé.

Dossiers couverts : `ios-native/Tsumi/Services` (sauf comptes, AniList, MyAnimeList, Trakt, Simkl, MDBList et reprise de lecture, documentés ailleurs), `ios-native/Tsumi/Widgets`, `ios-native/Shared`, `ios-native/TsumiWidgets`.

## Ce que cette partie fait pour l'utilisateur

- **Accueil** : bannière et rangées dans l'ordre choisi (reprendre, tendances, derniers épisodes sous-titrés ou doublés, saison en cours, genres, suggestions).
- **Recherche** : anime (AniList) et films ou séries (TMDB) ensemble ou séparément, avec tolérance aux fautes de frappe et recherche par capture d'écran.
- **Fiches** : détails, bande-annonce, relations, recommandations, distribution, liste des épisodes avec titres, images, résumés et épisodes « filler ».
- **Calendrier** : prochains épisodes d'anime, séries en cours de diffusion et films à venir (cinéma puis numérique).
- **My Lists** : une bibliothèque de films et séries avec statut, progression, note, favoris et listes personnelles, synchronisée avec Trakt, Simkl et MDBList.
- **For You** : suggestions tirées de ce qui a été aimé.
- **Notifications** : épisodes sortis, annonces, doublages retardés, sorties de films, nouveaux épisodes des séries suivies, notifications AniList.
- **Year in Review** : statistiques de l'année et image à partager.
- **Widgets** : « Continue Watching », « Next Episode » et compte à rebours (écran verrouillé et Dynamic Island).

## Deux mondes à ne pas confondre

| | Anime | Films et séries |
|---|---|---|
| Source des fiches | AniList | TMDB |
| Liste de l'utilisateur | compte AniList ou MyAnimeList | My Lists, dans un fichier de l'appareil |
| Dépend du profil connecté | oui | non : une seule bibliothèque par appareil |
| Synchronisation | le compte lui-même | Trakt, Simkl, MDBList (facultatif) |
| Identifiant interne | `al-<id>` | `tmdb-movie-<id>` ou `tmdb-tv-<id>` (dans la bibliothèque : `movie-<id>`, `tv-<id>`) |

Une table de correspondance (`AnimeMappingsService`) relie les deux. Elle évite notamment qu'un anime connu de TMDB entre dans My Lists par une synchronisation.

## Fonctionnement

### Démarrage et cycle de vie (`Services.swift`)

1. `Services.start()` lance les listes, le calendrier, les notifications, les alertes de films, la bibliothèque et sa synchronisation. Il construit aussi les rangées de l'accueil et précharge la table de correspondance.
2. **Passage en arrière-plan** : la bibliothèque, l'état de synchronisation et la mémoire des fiches sont écrits sur le disque. Les notifications en attente partent et iOS reçoit une demande de réveil (au plus tôt 15 minutes plus tard).
3. **Réveil par iOS** (`BGAppRefreshTask`) : vérification des notifications AniList, du calendrier, des films et de la bibliothèque (40 titres au plus), puis mise à jour des widgets. iOS décide seul du moment.
4. **Retour au premier plan** : les vérifications trop anciennes sont refaites.
5. **Alerte mémoire** : les fiches qui ne sont pas dans une liste sont en partie oubliées.

`Services.swift` traite aussi les liens `tsumi://` et `shiru://` (fiche, film, série, lecture, calendrier, Watch Together, connexions) et les liens web d'AniList et de MyAnimeList.

### Accueil (`HomeSectionsService.swift`)

1. Le catalogue complet des rangées est construit à partir des réglages : rangées fixes, listes du compte, bibliothèque, suggestions, sections personnalisées, sections « Western ».
2. Seules les rangées présentes dans `homeSections` sont gardées, dans cet ordre. Celles qui demandent un compte sont masquées sans connexion.
3. Chaque rangée sait charger ses pages : l'interface ignore d'où viennent les données.
4. Une modification des listes ou des réglages augmente `revision` et recharge tout. Un changement de calendrier ne recharge que la rangée d'épisodes concernée.

« Sequels You Missed » et « Stories You Missed » n'existent qu'avec AniList : les listes MyAnimeList n'ont pas les relations. « Continue Watching » retire les titres à jour quand les doublages sont préférés ou avec MyAnimeList.

### Recherche (`SearchRelevance.swift`, `HomeSectionsService.searchMedia`)

1. Avec un texte et sans tri choisi, les résultats sont classés par pertinence : titre exact, début du titre, mots entiers, puis correspondances approximatives.
2. Les titres déjà connus de l'appareil qui ressemblent à la recherche sont ajoutés à la première page.
3. Avec un tri choisi, l'ordre de la source est utilisé.
4. Les règles de score doivent rester identiques à celles de la version PC (`common/modules/search/relevance.js`).

La recherche par image envoie la capture, ou son adresse, au service trace.moe.

### Fiche et épisodes (`MediaDetailsService.swift`)

La liste des épisodes d'un anime est faite en deux temps, pour ne pas attendre les services lents :

1. **Première passe** : ani.zip, Kitsu et le calendrier AniList. Chaque source a 10 secondes ; au-delà, la fiche continue sans elle.
2. **Seconde passe** : les titres manquants et les marques « filler » et « récap » viennent de Jikan, par pages de 100 épisodes.

Un éventuel épisode 0 (prologue) est détecté. Les titres et images d'épisodes lointains ne sont pas montrés avant la semaine de leur sortie.

Pour une série TMDB, les saisons sont lues en parallèle puis numérotées à la suite. Une saison qui ne répond pas est remplacée par des épisodes sans titre, afin de ne pas décaler les suivants.

### Calendrier (`AnimeScheduleService.swift`, `MovieReleases.swift`)

1. Trois flux publics (sous-titré, doublé, hentai) sont surveillés par un petit fichier d'état, relu toutes les 5 minutes environ.
2. Un flux n'est téléchargé que s'il a changé.
3. Si GitHub limite les requêtes, l'application attend le délai demandé et utilise la copie enregistrée ou un miroir, qui peut avoir jusqu'à 12 heures de retard.
4. Les séries « Western » viennent de TMDB, avec TVmaze en secours pour les dates.
5. Les films apparaissent au cinéma puis en numérique, dans les 60 jours à venir. La région vient de l'appareil et des langues, avec les États-Unis en dernier recours.

### Notifications (`AppNotificationsService.swift`, `MovieAlertsService.swift`)

- Les notifications sont calculées sur l'appareil : il n'y a pas de serveur push.
- Elles sont regroupées pendant 15 secondes, 20 notifications système au plus par envoi.
- L'historique garde 300 éléments.
- `ReleaseNotifyStore` retient ce qui a déjà été annoncé, pour éviter les doublons.
- La cloche d'un film est vérifiée toutes les 6 heures. Elle annonce la sortie au cinéma, puis la sortie numérique, puis disparaît (au plus tard après 548 jours).
- Les nouveaux épisodes de My Lists concernent les séries en cours ou terminées par l'utilisateur.

### My Lists (`LibraryStore.swift`, `LibraryLogic.swift`)

1. Un titre existe dans la bibliothèque dès qu'il a un statut, une note, un favori ou une liste.
2. La progression d'une série est comptée à travers les saisons (l'épisode 1 de la saison 2 suit le dernier de la saison 1).
3. Les données TMDB sont relues chaque heure pour les titres qui en ont besoin : séries en cours toutes les 12 heures, séries terminées tous les 30 jours.
4. L'export produit un fichier JSON. À l'import, l'entrée la plus récente gagne.
5. Un fichier abîmé est mis de côté (`.damaged-<date>.json`) au lieu d'être écrasé.

### Synchronisation de la bibliothèque (`LibrarySync.swift`, `LibrarySyncPlan.swift`)

1. **Lecture** : l'application compare ce que le service disait la dernière fois à ce qu'il dit maintenant. Seules les différences sont appliquées.
2. **Protection** : si plus de 10 titres et plus de 30 % disparaissent d'un coup, ces suppressions sont ignorées.
3. **Écriture** : chaque modification locale est mise en attente, puis envoyée par groupes de 100. Un envoi refusé est réessayé, 5 fois au plus.
4. **Rythme** : 40 secondes après le lancement, toutes les 15 minutes, 4 secondes après une modification (2 minutes pendant une lecture) et 10 secondes après le retour du réseau.
5. Les anime sont exclus. Si la table de correspondance ne peut pas être chargée, la synchronisation est reportée.

Les règles détaillées sont dans `ios-native/PARITY/sync.md`.

### Suggestions (`ForYouLogic.swift`, `ForYouService.swift`)

1. Douze titres de départ au plus sont choisis parmi les mieux notés, favoris et récents. Le choix varie un peu chaque jour.
2. TMDB ou AniList indique ce qui leur ressemble.
3. Les candidats sont classés selon le nombre de titres qui y mènent, leur note et les genres aimés.
4. Les titres déjà dans une liste sont exclus. Quarante suggestions au plus.

### Year in Review (`YearReviewService.swift`, `YearReviewStats.swift`)

1. L'activité AniList de l'année est lue page par page, avec une pause quand AniList limite les requêtes.
2. Les statistiques sont calculées sur l'appareil : épisodes, heures, genres, studios, plus longue série de jours, journée record.
3. L'année en cours est complétée toutes les 3 heures au plus. Une année passée n'est plus relue une fois complète.
4. Les films et séries sont comptés à partir de l'historique local de lecture.
5. La bannière d'accueil apparaît en décembre et en janvier.

Les règles de calcul sont dans `ios-native/PARITY/year-review.md`.

### Widgets et compte à rebours

1. L'application écrit une photo des listes (`widget-snapshot.json`) et de petites affiches dans un dossier partagé avec l'extension, puis demande à iOS de rafraîchir les widgets si quelque chose a changé.
2. Le nom du dossier partagé (App Group) dépend de la façon dont l'application a été signée. `TsumiSharedContainer` essaie donc plusieurs noms et garde le premier où il peut écrire.
3. Sans dossier partagé, l'utilisateur entre son nom AniList dans la configuration du widget. Celui-ci lit alors sa liste publique.
4. Le compte à rebours est démarré depuis une fiche, ou automatiquement pour les titres suivis si le réglage est actif. Quatre automatiques au plus.
5. iOS n'autorise le démarrage que lorsque l'application est ouverte, et arrête une activité après 8 heures.

## Fichiers

### `ios-native/Tsumi/Services`

| Fichier | Rôle |
|---|---|
| `Services.swift` | Point d'entrée : démarrage, cycle de vie, liens, vidage des caches |
| `ServiceSupport.swift` | Outils communs : limiteur de requêtes, requêtes partagées, dates, texte, réseau, messages |
| `MediaStore.swift` | Mémoire commune des fiches et de leurs compléments ; ajoute les entrées MyAnimeList aux fiches |
| `HomeSectionsService.swift` | Rangées de l'accueil, bannière, chargement de la recherche |
| `SearchRelevance.swift` | Score et classement des résultats de recherche |
| `MediaDetailsService.swift` | Fiche complète, liste des épisodes, bande-annonce, amis |
| `AnimeHelpers.swift` | Nombre d'épisodes, épisode 0, prochaine diffusion, genres et tags, recherche par image, AniSkip |
| `AnimeMappingsService.swift` | Correspondances entre services, données d'épisodes (ani.zip, Kitsu, Jikan) |
| `AnimeScheduleService.swift` | Flux de sorties, annonces, retards, page Calendrier |
| `AnimeProgressService.swift` | Position de lecture locale par épisode |
| `MALDubsService.swift` | Liste des anime doublés |
| `TMDBService.swift` | Films et séries : recherche, fiches, saisons, calendrier, images |
| `MovieReleases.swift` | Règles des dates de sortie des films |
| `MovieAlertsService.swift` | Cloche des films |
| `AppNotificationsService.swift` | Notifications système et liste de notifications |
| `LibraryLogic.swift` | Règles de My Lists (progression, statuts, tri, nouveaux épisodes) |
| `LibraryStore.swift` | Stockage de My Lists, lecture TMDB, export et import |
| `LibrarySections.swift` | Filtres de l'écran My Lists et rangées d'accueil associées |
| `LibrarySync.swift` | Déroulement de la synchronisation avec Trakt, Simkl et MDBList |
| `LibrarySyncPlan.swift` | Calcul des différences et des requêtes à envoyer |
| `ForYouLogic.swift` | Règles de classement des suggestions |
| `ForYouService.swift` | Chargement des suggestions |
| `PeopleLogic.swift` | Distribution d'un titre, filmographie d'une personne |
| `PeopleService.swift` | Requêtes TMDB des personnes, titres déjà vus |
| `YearReviewStats.swift` | Calculs du bilan de l'année |
| `YearReviewService.swift` | Lecture de l'activité AniList, cache, écran |
| `AppUpdateChecker.swift` | Recherche d'une nouvelle version sur GitHub |
| `SleepTimer.swift` | Minuterie de veille du lecteur |

### Widgets

| Fichier | Rôle |
|---|---|
| `Tsumi/Widgets/TsumiWidgetBridge.swift` | Préparation et écriture des données des widgets, préférences |
| `Tsumi/Widgets/LiveCountdownManager.swift` | Démarrage, mise à jour et fin des comptes à rebours |
| `Tsumi/Widgets/WidgetsSettingsView.swift` | Écran Settings > Widgets et bouton minuterie des fiches |
| `Shared/TsumiWidgetSnapshot.swift` | Format des données partagées, liens des widgets |
| `Shared/TsumiSharedContainer.swift` | Recherche du dossier partagé, miniatures |
| `Shared/TsumiCountdownAttributes.swift` | Données du compte à rebours |
| `TsumiWidgets/TsumiWidgetsBundle.swift` | Déclaration de l'extension, configuration, styles |
| `TsumiWidgets/WidgetData.swift` | Lecture des données, ou de la liste AniList publique |
| `TsumiWidgets/ContinueWatchingWidget.swift` | Widget « Continue Watching » (petit, moyen, grand) |
| `TsumiWidgets/NextEpisodeWidget.swift` | Widget « Next Episode » (accueil et écran verrouillé) |
| `TsumiWidgets/CountdownLiveActivity.swift` | Affichage du compte à rebours |
| `TsumiWidgets/Info.plist` | Déclaration de l'extension |

## Données conservées

### Fichiers (Application Support)

| Fichier | Contenu |
|---|---|
| `tsumi-library.json` | My Lists |
| `tsumi-library-sync.json` | Dernier état lu chez chaque service, modifications en attente |
| `tsumi-media-store.json` | Fiches connues (4000 au plus), écrites au plus une fois par minute |
| `tsumi-notifications.json` | Liste de notifications (300 au plus) |
| `tsumi-anime-progress.json` | Positions de lecture (2000 au plus) |

### Dossier partagé avec les widgets

`TsumiWidgets/widget-snapshot.json` et `TsumiWidgets/Covers/`. L'extension garde aussi son propre cache quand un nom AniList est configuré.

### UserDefaults

| Clé | Contenu |
|---|---|
| `tsumi.services.notifyState` | Dernières sorties et annonces déjà notifiées |
| `tsumi.services.movieAlerts` | Films dont la cloche est active |
| `tsumi.widgets.v1` | Préférences du compte à rebours |
| `tsumi.liveCountdown.autoStarted` | Comptes à rebours déjà lancés automatiquement |
| `tsumi.liveCountdown.carryOver` | Prochain épisode à relancer |
| `tsumi.update.dismissedVersion` | Version dont la bannière a été fermée |

`tsumi.services.animeEpisodeProgress` est une ancienne clé, déplacée une seule fois vers un fichier.

### Cache temporaire (`DiskCache`)

| Données | Durée |
|---|---|
| Fiche TMDB | 12 heures à 3 jours |
| Distribution d'un titre | 7 jours |
| Suggestions TMDB | 3 jours |
| Images TMDB | 30 jours |
| Table de correspondance | 1 jour, puis servie pendant la mise à jour |
| Bilan de l'année | 400 jours, avec mise à jour de l'année en cours |

Une copie expirée est encore utilisée hors ligne ou quand le service ne répond pas. Vider les caches ne supprime pas My Lists.

Ces fichiers ne sont pas une base de données : ce sont des fichiers JSON. Les jetons de connexion sont dans le Trousseau (Keychain) et sont gérés par la partie « comptes ».

## Services extérieurs

| Service | Usage |
|---|---|
| AniList | Fiches, recherche, calendrier, activité de l'année, liste publique des widgets |
| TMDB | Films, séries, personnes, dates de sortie, images |
| ani.zip, Kitsu | Titres, images et résumés des épisodes |
| Miroirs Jikan | Titres d'épisodes, filler, récap, bandes-annonces |
| animap, Fribb anime-lists | Correspondances entre identifiants |
| Flux AniSchedule (GitHub, miroir CDN) | Sorties sous-titrées et doublées |
| MAL-Dubs (GitHub) | Anime doublés |
| TVmaze | Dates d'épisodes de secours |
| trace.moe | Recherche par image |
| Trakt, Simkl, MDBList | Synchronisation de My Lists |
| GitHub | Recherche d'une nouvelle version |

Les principaux services ont un limiteur. Pour AniList, il suit le quota annoncé par le serveur et garde une réserve pour les actions de l'utilisateur.

## Réglages qui agissent ici

| Réglage | Effet |
|---|---|
| `homeSections`, `customSections`, `westernSections` | Rangées de l'accueil, ordre, tri, formats |
| `homeLibraryRows`, `homeForYouRows` | Rangées My Lists et For You |
| `bannerProvider`, `hentaiBanner` | Contenu de la bannière |
| `hideMyAnime` | Masque des rangées les anime déjà dans la liste |
| `adult` | Filtre du contenu adulte |
| `preferDubs`, `cardAudio` | Doublages dans les listes, les cartes et les notifications |
| `titleLang` | Langue des titres |
| `systemNotify`, `aniNotify`, `toasts` | Notifications système, notifications AniList, messages à l'écran |
| `releasesNotify`, `subAnnounce`, `dubAnnounce`, `hentaiAnnounce` | Sorties et annonces à signaler |
| `libraryNotify` | Nouveaux épisodes de My Lists |
| `traktLibrary`, `simklLibrary`, `mdblistLibrary` | Synchronisation de My Lists par service |
| Settings > Widgets | Démarrage automatique du compte à rebours et délai (1 à 8 heures) |

## Limites connues

- **Notifications non garanties à l'heure** : application fermée, tout dépend du réveil accordé par iOS.
- **Widgets et compte à rebours automatique limités aux anime** : ils lisent la liste AniList ou MyAnimeList, pas My Lists.
- **My Lists est commune à tous les profils** de l'appareil.
- **Pas de Year in Review avec MyAnimeList** : ce service ne fournit pas l'activité.
- **Films et séries du bilan** : le calcul repose sur les positions de lecture locales. Un film revu ne compte qu'une fois, et ce qui a été vu sur un autre appareil est absent.
- **Classification et plateformes de streaming** : seules les données des États-Unis sont affichées.
- **Films du jour** : le calendrier ne montre que les dates à venir. Un film disparaît donc à minuit, le jour de sa sortie.
- **Hors ligne** : seules les données déjà lues sont disponibles.
- **Listes AniList privées** : un widget configuré avec un nom d'utilisateur ne peut pas les lire.

## Repères pour un développeur

- Beaucoup de fichiers sont le portage d'un module de `common/modules`. Le commentaire en tête de fichier indique lequel. Les règles pures (`...Logic`, `...Stats`, `...Plan`) doivent rester alignées avec la version PC.
- `MediaStore.ingest` est le passage obligé des fiches : il fusionne les données et applique les entrées de liste.
- Après un changement de profil, une réponse demandée par le profil précédent ne doit pas être enregistrée. `MediaDetailsService.details` montre le contrôle à faire (`viewerKey`).
- Les écarts volontaires avec la version PC sont listés dans `ios-native/PARITY/`.
