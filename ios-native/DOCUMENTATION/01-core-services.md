# Cœur de l'app, comptes, listes et suivi

Ce document décrit le code tel qu'il est dans `ios-native/Tsumi/App`, `Core` et une partie de `Services`. Aucune clé, aucun jeton ni identifiant client n'y est recopié.

## 1. Ce que cette partie fait pour l'utilisateur

- Démarre l'app, affiche les onglets et ouvre les liens qui mènent à Tsumi.
- Connecte un compte **AniList** ou **MyAnimeList**, plus d'autres profils sur le même appareil.
- Charge les listes (en cours, prévus, terminés...), les garde lisibles hors connexion et les met à jour après un épisode.
- Affiche la fiche d'un titre : informations, titres liés, recommandations, épisodes, saisons, avis des personnes suivies.
- Retient où on s'est arrêté dans chaque épisode, sur l'appareil et, si l'option est active, sur les autres appareils.
- Envoie l'activité de lecture à **Trakt**, **Simkl** et **MDBList** quand ils sont connectés.
- Conserve les réglages, tient un journal de diagnostic local, signale les nouvelles versions et gère la minuterie de sommeil.

## 2. Comment ça marche

### 2.1 Démarrage et vie de l'app

1. `TsumiApp` ouvre la fenêtre (thème sombre, taille d'interface et couleur d'accent choisies dans les réglages).
2. `Services.start()` charge les listes en cache, puis lance les tâches régulières :

| Tâche | Fréquence |
|---|---|
| Listes AniList / MyAnimeList | 15 min, et au retour dans l'app après 5 min |
| Calendrier des sorties | 5 min |
| Notifications | 5 min |
| Liste des doublages | 1 h |
| Bibliothèque films et séries (données) | 1 h |
| Synchronisation de la bibliothèque avec les services connectés | 15 min |
| Alertes de sortie de films | 6 h |

3. Trois secondes après l'ouverture, l'app vérifie si une session AniList ou MyAnimeList est expirée.
4. En arrière-plan, les données en attente sont écrites sur le disque. iOS suspend ensuite ces boucles ; un rafraîchissement séparé, décidé par iOS, sert aux notifications et aux widgets.
5. Au retour au premier plan, la bibliothèque et les alertes de films sont vérifiées tout de suite. Les listes AniList / MyAnimeList ne le sont pas : elles attendent leur prochain tour.
6. Si iOS signale un manque de mémoire, les caches en mémoire sont réduits.

**Navigation.** Sur iPhone : Home, Search, Schedule, Watch Together, Settings. L'iPad ajoute Catalogs et My Lists. `AppRouter` retient l'onglet, la fiche ouverte, les pages de personnes (avec retour) et la recherche en attente.

**Liens reconnus.** Les liens `tsumi://` (et l'ancien `shiru://`) ouvrent un anime, un film, une série, une recherche, le calendrier ou un salon Watch Together, et reçoivent les retours de connexion. Les liens d'anime anilist.co et myanimelist.net sont aussi compris.

### 2.2 Connexion et profils

1. **AniList** : la page de connexion s'ouvre dans l'app et le jeton est récupéré à la fin. S'il n'est pas détecté, on peut le coller à la main. AniList ne fournit pas de renouvellement : le jeton dure environ un an.
2. **MyAnimeList** : connexion par code (OAuth avec PKCE). Le jeton est renouvelé automatiquement après 14 jours environ, pour une validité de 31 jours.
3. L'app garde un profil actif et jusqu'à 5 autres.
4. Changer de profil vide les données du précédent (entrées de liste, favoris, flux, positions reprises), puis recharge celles du nouveau.
5. **Sync List Entries** se règle par profil : un changement fait sur le profil actif est recopié sur les profils activés. Une mise à jour automatique ne fait jamais reculer un *autre* profil.
6. Un lien externe contenant un jeton AniList que l'app n'a pas demandé est protégé par une vérification, pour qu'on ne puisse pas connecter quelqu'un à son insu.

**Session expirée.** `SessionExpiry` lit la date de fin du jeton et prévient une fois par session, dès 7 jours avant la fin, avec « Log in again » et « Log out ». Un jeton AniList mort n'est plus envoyé : les recherches publiques continuent, les modifications sont refusées, et la dernière liste connue reste affichée.

### 2.3 Listes et progression

1. La liste du compte est lue dans le cache, puis téléchargée. Si une modification a été enregistrée pendant le téléchargement, celui-ci est refait (trois essais au total) pour ne pas remettre l'ancienne valeur.
2. Une modification manuelle (statut, note, progression, suppression) part vers le service. L'affichage local change après la réponse positive.
3. Après un épisode, quand le seuil **Threshold** (85 % par défaut) est atteint :
   - l'app calcule le numéro d'épisode, épisode 0 compris ;
   - elle relit l'entrée sur AniList ou MyAnimeList, au cas où un autre appareil l'aurait avancée ;
   - elle ne fait rien si la progression est déjà plus élevée ;
   - au dernier épisode d'un titre déjà sorti, le statut devient terminé, et le nombre de revisionnages augmente s'il s'agissait d'un revisionnage ;
   - le changement est recopié sur les autres profils activés.
4. Sans connexion, ou si le service est en panne, **toute modification** (épisode vu, statut, note, suppression) s'affiche tout de suite sur l'appareil et attend dans une file par compte (`Downloads/DownloadProgressQueue.swift`). Elle part seule, dans l'ordre, au retour de la connexion. Settings > Trackers > **Waiting to Be Sent** montre ce qui attend.
5. Le message « List Updated » a un bouton **Undo** qui remet l'ancienne valeur, y compris sur les profils synchronisés. S'il arrive pendant la lecture en plein écran, il reste visible 10 secondes après la sortie du lecteur.
6. Lancer un titre terminé le passe en revisionnage, à partir du début.

Les films et séries de TMDB ne passent pas par AniList : leur liste est tenue par la bibliothèque locale, documentée ailleurs.

### 2.4 Fiche d'un titre et épisodes

1. La fiche s'affiche avec ce que l'app connaît déjà.
2. Les détails complets arrivent ensuite, avec titres liés, recommandations et images.
3. Les épisodes se chargent en **deux passes** : d'abord la liste (ani.zip, Kitsu, calendrier), ensuite les titres manquants et les marques « filler » ou « récap » (Jikan). Chaque source a 10 secondes ; la fiche propose « Retry » si la première passe dépasse 30 secondes.
4. Pour une série TMDB, les saisons sont demandées en parallèle ; une saison en échec est remplacée par des épisodes génériques.

### 2.5 Reprise de lecture

**Sur l'appareil.** `AnimeProgressService` garde la position de chaque épisode, avec une écriture toutes les 5 secondes au plus et au passage en arrière-plan.

**Entre appareils (anime).** Si **syncPlaybackPosition** est actif :

1. L'app ajoute une ligne `[Tsumi]` à la note personnelle du titre sur AniList ou MyAnimeList. Elle contient l'épisode, la position, l'appareil et la date. Le reste de la note est conservé.
2. Elle est écrite à la pause (après 3 s), toutes les 2 minutes, à la fermeture et en arrière-plan, à partir de 30 secondes de lecture.
3. Un autre appareil propose de reprendre si l'écart dépasse 15 secondes et si la position est plus récente.
4. La ligne est retirée quand l'épisode est considéré comme vu.

La note étant stockée sur le service, sa visibilité dépend des réglages du compte.

**Films et séries TMDB.** La reprise s'appuie sur le pourcentage enregistré par Trakt.

### 2.6 Trakt, Simkl et MDBList

| Service | Connexion | Particularités |
|---|---|---|
| Trakt | Page web sécurisée d'iOS (OAuth, PKCE) | Donne aussi la position de reprise |
| Simkl | Code à saisir sur le site | Jeton de 7 jours ; après un refus dû à un envoi trop rapproché, nouvel essai environ 21 s plus tard |
| MDBList | Page web sécurisée, ou clé API personnelle | Jeton de 30 jours avec la connexion web |

L'app envoie début, pause et fin de lecture (« scrobble »). Chaque service a sa file, pour qu'une panne de l'un ne bloque pas les autres. Après un saut dans la vidéo, Trakt et MDBList reçoivent un nouveau départ, pas Simkl.

Un épisode terminé hors connexion est gardé par `ScrobbleQueue` et envoyé à Trakt, Simkl et MDBList au retour d'internet. Trakt reçoit la vraie date de visionnage ; pour Simkl et MDBList, c'est la date d'envoi.

La position d'un épisode arrêté hors connexion est gardée par `PositionQueue`, puis écrite dans la note AniList ou MyAnimeList, ou sur Trakt pour les films et séries. Elle ne remplace jamais une position plus récente d'un autre appareil.

L'identifiant d'application de chaque service est fourni à la compilation. S'il est absent, Trakt et Simkl sont indisponibles et MDBList n'accepte que la clé API.

### 2.7 Protection contre les limites et les pannes

- **AniList** : 90 requêtes par minute au plus, dont 5 réservées aux modifications. L'app suit la limite annoncée par le serveur et réessaie jusqu'à 4 fois en cas de limite atteinte ou d'erreur serveur.
- **MyAnimeList** : 20 requêtes par 4 secondes, avec un espacement d'une seconde et 2 places réservées aux modifications.
- Deux demandes identiques simultanées partagent la même réponse.
- Si AniList ne répond plus, l'app retente toutes les 15 à 25 secondes et utilise ce qu'elle a gardé.
- Une donnée périmée est servie si le réseau échoue.

### 2.8 Anti-spoiler, journal, mises à jour, minuterie

- **Anti-spoiler** : cinq niveaux, `off`, `minimal`, `moderate`, `strict`, `hermit`. Il s'applique aux statuts choisis (en cours et revisionnage par défaut).
- **Journal** : local, jamais envoyé automatiquement. Liens, jetons et adresses e-mail y sont masqués. Il note aussi les démarrages, les plantages signalés par iOS, la mémoire et la température. Les messages des extensions sont limités à 60 lignes par 10 secondes.
- **Mises à jour** : la dernière version publiée sur GitHub est vérifiée au plus toutes les 6 heures. Le bandeau peut être fermé pour une version donnée.
- **Minuterie de sommeil** : 15, 30, 45, 60, 90 minutes, ou fin de l'épisode. Avertissement dans la dernière minute, prolongation possible de 15 minutes. Elle n'est pas gardée si l'app est fermée.

## 3. Fichiers et rôles

**App**

| Fichier | Rôle |
|---|---|
| `App/TsumiApp.swift` | Point d'entrée, thème, taille et couleur |
| `App/RootView.swift` | Onglets, bandeaux, mini-lecteur, messages, liens, cycle de vie |
| `App/ScreenAwake.swift` | Garde l'écran allumé pour le lecteur ou les téléchargements |
| `App/AppRouter.swift` | Onglet actif, fiche ouverte, pages de personnes, recherche en attente |

**Core**

| Fichier | Rôle |
|---|---|
| `Core/Models.swift` | Types communs : titre, épisode, entrée de liste, statut |
| `Core/Settings.swift` | Tous les réglages, valeurs par défaut, sauvegarde |
| `Core/Cache.swift` | Cache des réponses sur disque et en mémoire |
| `Core/HTTP.swift` | Requêtes réseau, délai de 30 s, journalisation masquée |
| `Core/AppLog.swift` | Écriture et masquage du journal |
| `Core/AppLogSession.swift` | Démarrages, plantages, mémoire, température, économie d'énergie |
| `Core/SpoilerProtection.swift` | Règles de l'anti-spoiler |

**Services**

| Fichier | Rôle |
|---|---|
| `Services/Services.swift` | Regroupe les services, tâches régulières, liens, vidage des caches |
| `Services/ServiceSupport.swift` | Erreurs, limiteur de requêtes, dates, saisons, texte, état réseau, messages |
| `Services/AccountStore.swift` | Profils et jetons enregistrés |
| `Services/ProfilesService.swift` | Connexion, changement de profil, déconnexion |
| `Services/SessionExpiry.swift` | Détection et message de session expirée |
| `Services/AniListService.swift` | Échanges avec AniList |
| `Services/MyAnimeListService.swift` | Échanges avec MyAnimeList, renouvellement du jeton |
| `Services/MediaListService.swift` | Listes, progression, synchronisation entre profils, filtres |
| `Services/ListEdit.swift` | Modification de liste en attente, règles de regroupement |
| `Services/ScrobbleQueue.swift` | Épisodes finis hors connexion, à envoyer aux services de suivi |
| `Services/PositionQueue.swift` | Positions de reprise prises hors connexion, à envoyer aux autres appareils |
| `Services/MediaStore.swift` | Mémoire commune des titres déjà vus par l'app |
| `Services/MediaDetailsService.swift` | Données de la fiche et liste des épisodes |
| `Services/AnimeProgressService.swift` | Position de lecture par épisode |
| `Services/PlaybackSyncService.swift` | Reprise entre appareils et envoi des scrobbles |
| `Services/PlaybackPositionNote.swift` | Lecture et écriture de la ligne `[Tsumi]` |
| `Services/TraktService.swift` | Compte et envois Trakt |
| `Services/SimklService.swift` | Compte et envois Simkl |
| `Services/MDBListService.swift` | Compte et envois MDBList |
| `Services/TrackerSupport.swift` | Outils communs aux trois services de suivi |
| `Services/AppUpdateChecker.swift` | Recherche d'une nouvelle version |
| `Services/SleepTimer.swift` | Minuterie de sommeil |

**Pour un développeur**

- Les identifiants internes sont `al-<id>` (AniList), `tmdb-tv-<id>` / `tmdb-movie-<id>` et `sora-...` (résultat d'un module).
- `MediaStore` est la référence pour l'affichage : une réponse ancienne qui y est réinjectée change ce que l'utilisateur voit.
- Les clés de cache AniList contiennent l'utilisateur, car les réponses incluent son entrée de liste. Après chaque attente réseau, il faut vérifier que le profil est encore le même.
- `ios-native/PARITY/services.md` et `sync.md` expliquent les écarts voulus avec l'app de bureau.

## 4. Données conservées

**Trousseau iOS (Keychain)**

| Élément | Contenu |
|---|---|
| `accounts.v1` | Profils AniList / MyAnimeList et leurs jetons |
| `trakt.v1`, `simkl.v2`, `mdblist.v1` | Accès aux services de suivi |
| `settings.w2gTurnCredential` | Mot de passe du relais Watch Together, exclu des exports |

Une copie protégée des comptes existe dans `Application Support/TsumiAccounts/`, exclue des sauvegardes. Elle sert aux installations hors App Store : une nouvelle signature peut rendre le trousseau illisible.

**Fichiers**

| Emplacement | Contenu | Limite |
|---|---|---|
| `Caches/TsumiCache/` | Réponses des services, dont `lists.v1.<compte>` | Les fichiers expirés sont gardés 30 jours, puis supprimés au lancement ; iOS peut vider ce dossier |
| `Application Support/tsumi-media-store.json` | Titres connus | 4 000 titres enregistrés, 6 000 en mémoire |
| `Application Support/tsumi-anime-progress.json` | Positions de lecture | 2 000 entrées |
| `Application Support/Logs/tsumi.log` et `tsumi-previous.log` | Journal | 3 Mo chacun, exclus des sauvegardes |

**UserDefaults**

| Clé | Contenu |
|---|---|
| `tsumi.settings.v1` | Tous les réglages |
| `tsumi.log.onScreen` | L'app était-elle à l'écran (aide à repérer un plantage) |
| `tsumi.cache.sha256Names` | Passage au nouveau nommage du cache effectué |
| `tsumi.update.dismissedVersion` | Version dont le bandeau a été fermé |
| `tsumi.services.cardAudio`, `tsumi.services.hentaiAnnounce`, `tsumi.services.releasesNotify.notOnList`, `tsumi.services.animeEpisodeProgress` | Anciennes clés, reprises puis remplacées |

Cette partie n'utilise pas de base de données : ce sont des fichiers JSON.

**Durée de quelques caches AniList**

| Donnée | Durée |
|---|---|
| Recherche, titre seul | 75 à 100 min |
| Groupe de titres par identifiant | 24 à 30 min |
| Notifications | 4 min |
| Avis des personnes suivies | 200 à 300 min |
| Recommandations | 25 à 33 h environ |

## 5. Services extérieurs

| Service | Usage |
|---|---|
| AniList | Compte, listes, recherche, fiches, notifications, note de reprise |
| MyAnimeList | Compte, listes, note de reprise |
| ani.zip, Kitsu, Jikan | Informations sur les épisodes ; correspondances entre bases |
| TMDB | Films, séries, images, saisons |
| Trakt, Simkl, MDBList | Suivi de lecture, si connectés |
| GitHub | Dernière version de l'app |
| GitHub Pages | Page relais au retour de connexion Trakt / MDBList |

## 6. Réglages qui agissent sur cette partie

| Domaine | Réglages (valeur par défaut) |
|---|---|
| Qualité et sous-titres | `streamQuality` (auto), `streamQualityMobile` (comme en Wi-Fi), `subtitleSize` (100), `subtitleColor` (blanc), `subtitleBackground` (aucun), `subtitleHeight` (0), `subtitleOverrideStyled` (non), `playerSwipeLevels` (oui) |
| Lecture et suivi | `playerAutocomplete` (oui), seuil (85 %), `playerAutoplay` (oui) |
| Langues | Sous-titres anglais, audio japonais, `preferDubs` (non) |
| Reprise | `syncPlaybackPosition` (oui) |
| Scrobble films et séries | Trakt, Simkl, MDBList : oui |
| Scrobble anime | Trakt non, Simkl oui, MDBList non |
| Bibliothèque reliée | `traktLibrary`, `simklLibrary`, `mdblistLibrary` (oui) |
| Affichage | Langue des titres (anglais), taille (1), couleur, bannière, sections de l'accueil |
| Contenu adulte | `adult` (aucun) |
| Anti-spoiler | Niveau (désactivé), statuts concernés |
| Messages | Tous, avertissements et succès, erreurs seules, aucun (tous) |
| Notifications | `systemNotify` (oui), `aniNotify` (toutes), `libraryNotify` (oui) |
| Réseau | `queryComplexity` (Complex) |
| Téléchargements | Qualité (la plus haute), simultanés (2, de 1 à 5), demander avant (oui), Wi-Fi seul (oui), ménage (jamais) |
| Extensions | `extensionFallback` (oui), `extensionOrder` |

**Sync List Entries** n’est pas un réglage général : il est enregistré avec chaque profil.

## 7. Limites connues

- Réglages, notifications et positions de lecture sont communs à tous les profils de l'appareil.
- Le cache des services n'est pas vidé au changement de profil ; les données propres à un utilisateur ont des clés séparées.
- Les tâches de 5 et 15 minutes ne tournent que lorsque l'app est ouverte.
- La recherche par titre est proche de celle du bureau, sans être identique.
- Annuler une connexion n'affiche aucun message.
- Application fermée, l'envoi des modifications en attente dépend du réveil accordé par iOS ; sinon il a lieu à l'ouverture.
- « Undo » ne retire pas un épisode d'anime déjà envoyé à Trakt, Simkl ou MDBList.
- La position de reprise d'un anime n'est envoyée que si le titre est dans la liste.
