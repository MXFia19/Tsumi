# Téléchargements et extensions

Dossiers : `ios-native/Tsumi/Downloads` (10 fichiers) et `ios-native/Tsumi/Extensions` (23 fichiers).

## À quoi ça sert

- **Extensions** : Tsumi ne contient aucune vidéo. Ce sont les extensions ajoutées par l'utilisateur (en collant une adresse) qui cherchent un titre, listent ses épisodes et donnent le lien de la vidéo. Quatre familles sont acceptées :

| Famille | Ce que c'est | Particularités |
|---|---|---|
| Sora | Un manifeste et un script JavaScript | Peut aussi servir de source dans la page Search |
| Stremio | L'adresse d'un serveur (addon) | Fournit aussi des catalogues à parcourir (écran Catalogs) |
| Seanime | Une extension JavaScript ou TypeScript | Seulement les fournisseurs de streaming en ligne |
| Nuvio | Un dépôt contenant plusieurs fournisseurs | A besoin d'un identifiant TMDB ; chaque fournisseur s'active séparément |

- **Téléchargements** : enregistrer un épisode sur l'iPhone, avec ses sous-titres et l'affiche, pour le regarder sans internet. On peut choisir la source, le serveur, la qualité et le son.

---

## Comment ça marche : les extensions

### Ajouter une extension

1. Dans Settings > Extensions, l'utilisateur colle une adresse et touche **Add**.
2. `ExtensionLoader` télécharge le manifeste et reconnaît la famille, dans cet ordre : Seanime, Nuvio, Stremio, Sora.
3. Un aperçu s'affiche avant l'installation : nom, version, sites mentionnés, et un avertissement si le script passe en http non chiffré.
4. **Install** l'ajoute. Si elle est déjà installée, le bouton devient **Update** et elle est remplacée sur place.

L'écran permet aussi de choisir l'extension **par défaut** (couronne), l'extension **favorite** (étoile, en tête des résultats), d'activer, de désactiver ou de supprimer.

### Au lancement de l'application

1. La liste est lue sur l'appareil, et les adresses dans le trousseau (Keychain).
2. Chaque extension installée est rechargée depuis son adresse.
3. Si le chargement échoue ou dépasse 8 secondes, la copie enregistrée sur l'appareil sert à la place.
4. Les chargements ratés sont retentés au retour de la connexion, ou avec **Retry**.
5. Un nouveau code reçu en https s'applique tout de suite (« Updated to… »). Reçu en http, il attend que l'utilisateur touche **Update**.

### Appuyer sur Play

`PlaybackRequestCoordinator` essaie dans cet ordre :

1. l'épisode **téléchargé**, s'il existe ;
2. le résultat Sora déjà choisi pour ce titre, s'il est mémorisé ;
3. l'extension **par défaut** : recherche, meilleur titre, épisodes, lien ;
4. les extensions **de secours**, une par une, si l'extension par défaut ne donne rien (voir ci-dessous) ;
5. la **liste des résultats** de toutes les extensions activées (40 s au plus par extension).

Un appui long ouvre directement la liste. Quand plusieurs serveurs sont proposés, un sélecteur s'affiche ; « Remember selection for this session » garde le choix jusqu'à la fermeture de l'application.

**Choix du titre** (`PlaybackResolver`) : 100 points si le titre est identique, 90 si l'un contient l'autre, 80 au plus selon les mots communs.

**Choix de l'épisode** : saison et numéro dans la saison, puis `/saison/épisode` dans le lien, puis saison déduite quand la numérotation repart, puis numéro unique. Un téléchargement utilise le mode strict : jamais un autre épisode à la place.

### Extensions de secours

- Réglage : Settings > Extensions > **Backup Extensions** (activé par défaut). L'ordre des essais se change avec les flèches.
- Une extension de secours n'est acceptée que si elle trouve **exactement le même titre** (`TitleMatch`). En cas de doute, la liste des résultats s'ouvre : mieux vaut demander que lancer un autre anime.
- La fenêtre d'attente dit pourquoi on change d'extension et permet de choisir à la main.
- Les téléchargements font de même. Si la source a été choisie dans la feuille de téléchargement, c'est l'interrupteur « Use another server or extension if this one fails » de cette feuille qui décide.

### Test des extensions

Settings > Extensions > **Test Extensions** (`ExtensionTest`) cherche un titre très connu avec chaque extension activée (One Piece, Breaking Bad ou Inception selon ce qu'elle propose), trois à la fois. Chaque extension reçoit ✅, ou ❌ avec la raison. **Copy Report** copie le résultat. Un ❌ peut aussi vouloir dire que le site est en panne ou n'a pas ce titre-là.

### Exécution et protections

- Chaque appel à un module Sora s'exécute dans un moteur JavaScript neuf, sur sa propre file, avec 30 secondes au plus.
- `SoraPrelude` lui fournit ce qu'un navigateur aurait : requêtes, minuteries, lecture de pages HTML, cryptographie de base. Pas de WebSocket ni de XMLHttpRequest.
- Un module ne peut pas joindre une adresse du réseau local, sauf s'il en vient. Les redirections vers le réseau local sont refusées.
- Une réponse est limitée à 20 Mo, une requête à 60 secondes en tout.
- Les images d'extensions sont limitées à 8 Mo et 40 mégapixels.
- L'écran n'affiche que le nom du site, car le reste d'une adresse peut contenir un jeton privé.

### Catalogues et résultats Sora

- **Catalogs** affiche une rangée par catalogue Stremio, chargée quand elle devient visible. Toucher le titre ouvre la grille complète, page par page. La recherche part après une demi-seconde sans frappe. Un titre reconnu comme anime est remplacé par sa fiche AniList.
- **Search** peut interroger un module Sora. Le résultat est relié à AniList ou TMDB. Si « Link results to AniList / TMDB » est désactivé pour ce module, le résultat s'ouvre tel quel, sans suivi de liste.

---

## Comment ça marche : les téléchargements

### Lancer un téléchargement

- Depuis le bouton d'un épisode, le menu **Download Next Episodes** (1, 3, 5, 12 ou tous ; par saison pour les séries) ou le lecteur.
- Si `downloadAsk` est activé, une feuille propose l'extension, le résultat, le serveur, la qualité et le son. Ces choix sont lus sur le premier épisode puis appliqués à tous.
- « Use another server or extension if this one fails » autorise les autres serveurs, puis les autres extensions.

### Déroulement

1. **File d'attente** : 1 à 5 téléchargements en même temps. La file attend quand l'appareil est hors ligne, ou en données mobiles si **Wi-Fi Only** est activé.
2. **Lien** : un lien frais est demandé à l'extension.
3. **Extras** : l'affiche et tous les sous-titres (40 au plus) sont enregistrés, y compris ceux annoncés dans un flux HLS.
4. **Type de flux** :

| Flux | Méthode |
|---|---|
| Fichier direct (MP4…) | Morceaux de 16 Mo si le serveur l'accepte, sinon d'un seul bloc |
| HLS non chiffré | Téléchargement HLS d'iOS (paquet `.movpkg`) ; en cas d'échec, segment par segment |
| HLS chiffré AES-128 | Segment par segment, relu par un petit serveur interne |
| DASH, DRM, MKV, WebM, page web | Refusé, avec un message |

5. **Fin** : l'épisode passe dans la liste terminée, groupé par titre.

États possibles : en attente, recherche du lien, en cours, en pause, terminé, échoué.

### Wi-Fi seul

- **Wi-Fi Only** est activé par défaut. En données mobiles (ou partage de connexion), les transferts s'arrêtent et reprennent seuls au retour du Wi-Fi.
- L'écran Downloads affiche « Downloads wait for Wi-Fi », avec **Use Mobile Data This Time** pour passer outre jusqu'au prochain Wi-Fi.

#### Ménage automatique

**Delete Watched Episodes** propose : jamais (par défaut), après visionnage, ou garder les 3 derniers épisodes vus de chaque titre.

- Seuls les épisodes vus *après* l'activation du réglage sont concernés.
- Un épisode pas encore vu, ou en cours de lecture, n'est jamais supprimé.
- Le ménage passe quelques secondes après la fermeture du lecteur ou le début d'un autre épisode, et au lancement.

### Nouveaux épisodes automatiques

« Download New Episodes Automatically », dans le menu de téléchargement d'une fiche, suit un titre en cours de diffusion. Seuls les épisodes sortis **après** l'activation sont pris.

1. `AutoDownload` regarde les sorties au lancement, au retour dans l'app, toutes les 20 à 25 minutes tant qu'elle est ouverte, et quand iOS la réveille.
2. Il cherche l'épisode sur la source du dernier téléchargement de ce titre, sinon sur l'extension par défaut.
3. S'il n'y est pas encore, il réessaie : toutes les 30 minutes le premier jour, puis toutes les 3 heures, puis toutes les 12 heures. Il abandonne après 14 jours.
4. Une fois trouvé, l'épisode rejoint la file normale, avec les mêmes règles (Wi-Fi seul, nombre à la fois, ménage).

Les titres suivis sont dans Downloads > **New Episodes** ; glisser une ligne pour arrêter. Un titre terminé est retiré tout seul.

### En cas de problème

- 2 nouveaux essais automatiques, chacun avec un lien frais, et 2 par segment.
- Pause et reprise gardent ce qui est déjà enregistré quand le serveur le permet.
- **Choose Another Source** relance l'épisode avec une autre source.
- Au lancement, l'application retrouve les transferts qu'iOS a continués, puis supprime les dossiers que plus aucun téléchargement n'utilise. Si la liste des téléchargements est abîmée, rien n'est supprimé et une copie de la liste est gardée.

### Application fermée ou en arrière-plan

- En temps normal, iOS continue les transferts.
- Sur certaines installations, iOS ne laisse pas l'application lire les fichiers obtenus ainsi. Tsumi le détecte, affiche « Keep Tsumi open to download » et ne télécharge plus que lorsqu'elle est ouverte. L'écran reste alors allumé tant que la page Downloads est affichée.

#### Continuer en arrière-plan

**Continue in the Background** (Settings > App > Downloads, désactivé au départ) garde l'app active quand on la quitte, seulement s'il reste des téléchargements. Les liens des épisodes suivants sont alors trouvés sans attendre un réveil d'iOS.

| Choix | Fonctionnement |
|---|---|
| Silent Sound | Un son vide tourne en boucle, mélangé au son des autres apps. Si un appel le coupe, l'app essaie de le relancer pendant quelques secondes |
| Location | L'app demande la position, sans la lire, la garder ni l'envoyer. Un appel ne la coupe pas. Si l'autorisation est refusée, le son vide prend sa place |

- Le démarrage se fait au moment où l'app quitte l'écran, car iOS refuse souvent plus tard. L'arrêt se fait au retour dans l'app ou à la fin des téléchargements.
- Sans connexion, ou en attente du Wi-Fi, l'app reste active 10 minutes au plus.
- La localisation utilise une précision de 100 m : depuis iOS 16.4, une demande moins précise peut être suspendue.
- Balayer l'app vers le haut arrête tout. La batterie s'use un peu plus vite.
- Apple réserve ces modes à d'autres usages : risque de refus sur l'App Store, sans effet sur un IPA installé soi-même.

### Lecture hors ligne

- Un épisode téléchargé est toujours préféré, même avec internet, y compris pour « épisode suivant ».
- Les HLS enregistrés par segments passent par un serveur interne, joignable seulement depuis l'iPhone (`127.0.0.1`).
- La progression à envoyer aux listes est gardée, séparément pour chaque compte, puis envoyée au retour de la connexion. Après 5 échecs, un message d'erreur s'affiche. Elle est effacée quand ce compte est déconnecté.

---

## Rôle de chaque fichier

### Downloads

| Fichier | Rôle |
|---|---|
| `DownloadCenter.swift` | Cœur : file d'attente, transferts, reprises, fin, lecture locale ; `DownloadResolver` trouve le lien |
| `DownloadSessions.swift` | Dossiers sur le disque, étiquettes des tâches, réception des événements d'iOS |
| `DownloadKeepAlive.swift`, `DownloadKeepAliveLogic.swift` | App gardée active en arrière-plan pendant les téléchargements (son vide ou localisation) |
| `DownloadParts.swift` | Fichier direct en morceaux de 16 Mo, puis assemblage (peut être interrompu) |
| `DownloadHLS.swift` | Lecture des playlists HLS, choix qualité et son, détection DRM, playlists locales |
| `DownloadLocalServer.swift` | Serveur interne qui relit les segments enregistrés |
| `DownloadSubtitles.swift` | Sous-titres enregistrés, assemblage des morceaux WebVTT d'un flux HLS |
| `DownloadProgressQueue.swift` | Progression en attente d'envoi aux listes |
| `DownloadModels.swift` | Types : téléchargement, source, options, états, qualités |
| `DownloadOptionsView.swift` | Feuille de choix source, serveur, qualité, son |
| `AutoDownload.swift`, `AutoDownloadLogic.swift` | Nouveaux épisodes téléchargés seuls, et leurs règles |
| `DownloadsView.swift` | Écran Downloads, bouton d'épisode, menu Download Next, section des réglages |

### Extensions

| Fichier | Rôle |
|---|---|
| `ExtensionManager.swift` | Liste installée, chargement, mises à jour, défaut et favori, adresses dans le trousseau |
| `ExtensionModels.swift` | Types communs et lecture souple du JSON |
| `ExtensionContext.swift` | Fonctions AniList et TMDB prêtées aux extensions par le reste de l'application |
| `ExtensionCalls.swift` | Reconnaissance et chargement d'une extension, appels, copie hors ligne |
| `ExtensionNetwork.swift` | Règles réseau : adresses locales, taille, délais, redirections, masquage |
| `ExtensionImages.swift` | Chargement limité des images d'extensions |
| `SoraRuntime.swift` | Exécution d'un module JavaScript, avec limite de temps |
| `SoraPrelude.swift` | JavaScript installé avant chaque module (fonctions d'un navigateur) |
| `SoraSearchSource.swift` | Module Sora comme source de la page Search |
| `SoraResultSource.swift` | Page d'un résultat Sora ouvert tel quel |
| `StremioAddon.swift` | Addons Stremio : catalogues, fiches, liens |
| `ProviderExtensions.swift` | Extensions Seanime et dépôts Nuvio |
| `StreamResponse.swift` | Lecture des réponses de lien (serveurs, en-têtes, sous-titres) ; serveur mémorisé pour la session |
| `PlaybackResolver.swift` | Choix du titre, de l'épisode et du serveur |
| `TitleMatch.swift` | Comparaison stricte de titres (secours) |
| `ExtensionTest.swift` | Écran Test Extensions |
| `PlaybackRequestCoordinator.swift` | Enchaînement après un appui sur Play |
| `DefaultLoadingView.swift` | Fenêtre d'attente de l'extension par défaut |
| `ExtensionPickerView.swift` | Liste des résultats de toutes les extensions |
| `ServerPickerView.swift` | Choix du serveur |
| `ExtensionSettingsView.swift` | Settings > Extensions, y compris les fournisseurs Nuvio |
| `CatalogsView.swift` | Écran Catalogs : rangées, grille, recherche |
| `ExtensionUIComponents.swift` | Couleurs, icône, badge, affiche et bandeau partagés |

---

## Données conservées

| Donnée | Emplacement |
|---|---|
| Vidéos, affiches, sous-titres | `Library/Application Support/Downloads/<id>/` |
| Liste des téléchargements | `Library/Application Support/Downloads/index.json` |
| Paquets HLS d'iOS | `Library/com.apple.UserManagedAssets.*` (`.movpkg`) |
| Progression à envoyer | UserDefaults `tsumi.downloads.offlineProgress` |
| Titres dont les nouveaux épisodes sont téléchargés | UserDefaults `tsumi.downloads.autoTitles` |
| Version où l'arrière-plan ne marche pas | UserDefaults `tsumi.downloads.foregroundSession` |
| Liste des extensions, sans adresses | UserDefaults `tsumi.extensions.v1` |
| Adresses des extensions | Keychain, service `org.tsumi.app.extensions` |
| Copie de secours des adresses | `Application Support/TsumiExtensionAddresses.json` (protégée, hors sauvegarde) |
| Copie hors ligne des extensions | `Application Support/TsumiExtensions/` |
| Défaut et favori | Réglages : `defaultExtension`, `starredExtension` |

L'identifiant d'un téléchargement a la forme `<titre>-s<saison>-e<épisode>`. Le dossier des téléchargements n'est pas inclus dans la sauvegarde iCloud. Le serveur mémorisé et les réponses des addons ne sont gardés qu'en mémoire.

---

## Services extérieurs

- Les serveurs des extensions installées, et les sites que leurs scripts contactent.
- **AniList** et **TMDB**, par les fonctions du reste de l'application : fiches, identifiants, saisons.
- **animap**, puis **api.ani.zip**, pour relier un anime à sa saison TMDB (gardé 30 jours).
- **Kitsu** et **YouTube** (miniatures) pour l'image en tête de la liste des résultats.

---

## Réglages qui agissent ici

| Réglage | Effet |
|---|---|
| `downloadAsk` | Affiche la feuille de choix avant de télécharger (activé par défaut) |
| `downloadQuality` | Qualité HLS : la plus haute (défaut), 1080, 720, 480, 360 ou la plus basse |
| `downloadMaxConcurrent` | Téléchargements simultanés, 1 à 5 (2 par défaut) |
| `downloadWifiOnly` | Pas de téléchargement en données mobiles (activé par défaut) |
| `downloadKeepAlive` | Garde l'app active en arrière-plan : `off` (défaut), `sound` ou `location` |
| `downloadCleanup` | Ménage : `never` (défaut), `watched` ou `keep3` |
| `extensionFallback`, `extensionOrder` | Extensions de secours (activé par défaut) et leur ordre |
| `defaultExtension`, `starredExtension` | Extension automatique, extension en tête des résultats |
| `preferDubs` | Demande la version doublée aux extensions Seanime qui la proposent |
| Langue de sous-titres préférée | Choix du sous-titre des addons Stremio et des fournisseurs |
| `titleLang`, `cards` | Langue des titres et taille des cartes dans Catalogs |
| « Link results… » (par module) | Relie ou non les résultats Sora à AniList / TMDB |
| Fournisseurs Nuvio (par dépôt) | Active ou coupe chaque fournisseur |

L'écran des réglages montre aussi l'espace utilisé et propose **Delete All Downloads**.

---

## Limites connues

- Les vidéos protégées (DRM), DASH, MKV et WebM ne se téléchargent pas. Les liens torrent ou externes des addons Stremio ne se lisent pas.
- Les sous-titres d'un flux HLS dans un format inhabituel (chiffrés, ou en MP4) ne sont pas enregistrés.
- App fermée, un nouvel épisode ne se télécharge que si iOS réveille l'app. Sinon, il attend l'ouverture.
- Les extensions Seanime utilisent leurs réglages par défaut : aucun formulaire ne permet de les changer.
- Un dépôt Nuvio ne donne rien pour un titre sans identifiant TMDB.
- Un module Sora ne garde rien d'un appel à l'autre.
- La liste des sites affichée avant l'installation est indicative : un script peut construire d'autres adresses.
- Une adresse d'extension perdue ne peut pas être devinée : il faut l'ajouter de nouveau, et l'entrée existante est alors réutilisée.

## Pour un développeur

- Points d'entrée : `PlaybackRequestCoordinator.shared.play`, `DownloadCenter.shared.download`, `ExtensionManager.shared`.
- Le démarrage et le retour au premier plan sont branchés dans `UI/Shell/AppWiring.swift` ; la lecture dans `UI/Shell/ShellPlayback.swift` ; les fenêtres dans `UI/Shell/ShellPresenters.swift`.
- Écarts voulus avec l'application de bureau : `PARITY/downloads.md` et `PARITY/extensions.md`.
