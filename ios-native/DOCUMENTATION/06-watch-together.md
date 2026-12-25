# Watch Together et Discord (iOS)

Dossiers : `ios-native/Tsumi/WatchTogether` et `ios-native/Tsumi/Discord`.

## À quoi ça sert

**Watch Together** permet à plusieurs personnes de regarder le même épisode en même temps, chacune sur son appareil (iPhone, application de bureau, site web). Dans un salon (« lobby »), on peut :

- lancer le même titre, avec lecture, pause et sauts synchronisés ;
- écrire dans un chat, envoyer des réactions, parler en vocal ;
- voir qui regarde quoi et qui est en retard ou en avance ;
- préparer une file d'épisodes (« Up next ») et voter ;
- inviter un membre à rejoindre l'épisode ;
- désigner un hôte, qui peut garder pour lui le contrôle de la lecture.

Il n'y a pas de serveur Tsumi : les appareils se parlent directement. Chacun utilise ses propres extensions pour trouver la vidéo. La vidéo elle-même n'est pas transmise par l'iPhone.

**Discord** affiche dans le profil Discord ce qui est regardé dans Tsumi (titre, épisode, affiche, progression, deux boutons). Sur iPhone, il faut lier son compte Discord une fois.

---

## Watch Together : fonctionnement

### 1. Créer ou rejoindre un salon

1. « Create Lobby » tire un code au hasard de 16 caractères hexadécimaux. Le créateur est le premier hôte. Le lien `tsumi://w2g/CODE` est copié automatiquement.
2. Pour rejoindre, on colle un code ou un lien. L'application entre dès qu'elle reconnaît un code complet. Un lien ouvert depuis une autre application fait la même chose et affiche l'écran du salon.
3. À chaque entrée dans un salon, l'appareil tire un nouvel identifiant de session. Deux appareils du même compte sont donc deux membres distincts.
4. L'identité envoyée est celle du compte AniList ou MyAnimeList actif **au moment d'entrer**. Sans compte, c'est un identifiant anonyme, avec un nom facultatif (32 caractères au plus).

### 2. Mise en relation

1. L'application se connecte à trois « trackers » WebTorrent publics. Ils servent uniquement à mettre les appareils en relation.
2. L'empreinte SHA-1 du code sert de point de rendez-vous.
3. Chaque appareil dépose des offres de connexion (5 par annonce) et répond à celles des autres.
4. Une connexion WebRTC directe s'ouvre entre chaque paire de membres. Des serveurs STUN aident à la trouver ; un serveur TURN personnel peut être ajouté dans les réglages.
5. Les messages sont de petits textes JSON, découpés en morceaux si nécessaire.

Si un tracker tombe, l'application réessaie après 10 à 65 secondes selon le nombre d'échecs. Elle relance aussi les annonces au retour au premier plan et quand le réseau change (Wi-Fi vers 4G).

### 3. Lancer un titre

- Quand un membre démarre un épisode, le titre et l'épisode sont envoyés aux autres (`media`).
- Un membre déjà dans le lecteur passe automatiquement au nouvel épisode.
- Un membre hors du lecteur, ou qui vient d'arriver, voit une carte « X is watching … » avec **Join** : rien ne démarre tout seul.
- Un résultat de module Sora lu tel quel n'est jamais partagé, car les autres ne pourraient pas l'ouvrir.

### 4. Rester synchronisé

- Une lecture, une pause ou un saut fait par l'utilisateur est envoyé aux autres, qui l'appliquent sans le renvoyer.
- Chaque membre envoie son état toutes les 3 secondes, et tout de suite s'il change. Un « ping » toutes les 10 secondes mesure le délai.
- Le badge « In sync » correspond à un écart d'au plus 1,5 seconde.
- **Auto-sync** : si l'écart avec l'hôte dépasse 2 secondes sur deux états de suite, le lecteur se recale, au plus une fois toutes les 10 secondes. Il ne fait rien si les vitesses de lecture diffèrent.
- **Resync** recale à la demande ; **Resync everyone** (hôte) recale tout le monde.
- **Start together** met tout le monde en pause au même endroit, puis lance un compte à rebours de 3 secondes.
- Une action venue d'un autre épisode que le nôtre n'est pas appliquée.

### 5. L'hôte et les modes

| Mode | Qui contrôle la lecture |
|---|---|
| Everyone | Tous les membres |
| Host only | L'hôte seul. Les autres sont remis à sa position et peuvent envoyer une demande (pause, reprise, saut) |

- L'hôte a 15 secondes pour répondre à une demande ; sans réponse, elle est refusée.
- Il peut transmettre son rôle, retirer un membre et changer de mode. Retirer un membre concerne tous les appareils de ce compte, jusqu'à la fin du salon.
- Si l'hôte part, un nouvel hôte est élu : le plus petit identifiant parmi les membres qui suivent le salon. Un élu qui ne confirme pas en 10 secondes est ignoré.
- Si l'iPhone de l'hôte passe en arrière-plan et que la vidéo s'y arrête, le rôle est transmis à un autre membre.

### 6. « Watch on my own »

On reste dans le salon (chat, vocal, statut) sans suivre ni piloter la lecture. Un hôte qui active ce mode transmet d'abord son rôle, si quelqu'un peut le prendre. Au retour, l'application se recale ou propose « Rejoin … ». Le choix est gardé pour le salon suivant.

### 7. Vocal

1. « Join voice » demande le micro. En cas de refus, on peut quand même écouter.
2. Une connexion audio séparée s'ouvre avec chaque membre en vocal. En cas d'échec, l'appelant réessaie après 3 secondes, 5 fois au plus.
3. Micro coupé ou bouton « Hold to talk » relâché : le micro est aussi coupé au niveau du système.
4. Le volume de chaque membre se règle pour soi seulement.
5. La vidéo baisse à 30 % quand quelqu'un parle (réglable).
6. Avec des écouteurs Bluetooth, le micro du téléphone est utilisé, pour garder la bonne qualité sonore de la vidéo.

### 8. File « Up next »

- La file appartient à l'hôte ; les autres en ont une copie. Un nouvel hôte reprend sa copie.
- Limites : 50 éléments et 20 suggestions en attente.
- L'hôte peut exiger son accord avant chaque ajout.
- Les votes sont affichés, mais ne changent pas l'ordre.
- À la fin de l'épisode de l'hôte, le premier élément démarre après 5 secondes (annulable dans le lecteur). Un compte à rebours de 5 secondes fait ensuite partir tout le monde ensemble.
- La minuterie de sommeil réglée sur « fin de l'épisode » bloque cet enchaînement.

### 9. Membres venus du site web

Un membre du site peut demander le lien de l'épisode en cours pour le lire dans son navigateur. L'iPhone le donne si le réglage l'autorise, et refuse :

- les fichiers téléchargés et les adresses locales ;
- les liens venant d'un addon Stremio (ils peuvent contenir une clé personnelle) ;
- les liens contenant un mot de passe ou une clé de compte ;
- les flux ouverts avec un cookie ou un en-tête privé.

Seuls les **noms** des en-têtes nécessaires sont envoyés, jamais leur valeur. Le chat indique quel membre a reçu le lien.

### 10. Protections

- Tout message reçu est vérifié (type, taille, plage de valeurs) ou ignoré.
- Les messages trop fréquents d'un membre sont ignorés.
- Une connexion qui copie l'identité d'un membre devient un membre à part, sans aucun droit.

---

## Discord : fonctionnement

1. **Link** (Réglages > Social) ouvre l'application Discord ou une page web. L'utilisateur accepte, puis Discord fournit des jetons.
2. Le jeton de renouvellement est gardé dans le Trousseau. Au lancement, l'application le renouvelle et se reconnecte seule. Sans compte lié, le SDK n'est pas chargé.
3. Le lecteur est lu une fois par seconde. Le statut est envoyé seulement s'il a changé, au plus toutes les 5 secondes.
4. En arrière-plan, le statut est effacé, sauf si la vidéo continue (son, image dans l'image, AirPlay).
5. **Unlink** efface le statut, déconnecte, supprime le jeton local et demande à Discord de le révoquer.

| Situation | Ce que voient les amis |
|---|---|
| Lecture | Titre, « Episode: N of M », affiche, progression, boutons |
| Pause dans le lecteur plein écran | Titre et épisode, sans progression |
| Pas de lecture, ou pause en mini-lecteur | « Browsing the library » |
| Contenu adulte | Statut générique, rien, ou affichage normal, selon le réglage |
| Mode Limited | Toujours « Browsing the library », sans bouton |
| Mode Disabled | Rien |

Boutons (deux au plus) : dans un salon, « Join Watch Together » vient en premier, puis la page du titre. Hors salon, la page du titre puis MyAnimeList ou « Download Tsumi ».

> Dans un salon, le bouton Discord contient le code du salon : toute personne qui voit ce statut peut le rejoindre.

---

## Fichiers

### WatchTogether

| Fichier | Rôle |
|---|---|
| `WatchTogetherClient.swift` | Cœur du salon : état, membres, envoi et réception des événements, hôte, synchronisation, invitations, file, liens avec le lecteur |
| `WatchTogetherView.swift` | Écran du salon : créer ou rejoindre, chat, membres, réglages du salon |
| `W2GPlayerOverlay.swift` | Interface dans le lecteur : bouton, panneau, bulles, avis, réactions, compte à rebours, demandes, invitations |
| `W2GVoiceQueueViews.swift` | Vues du vocal et de la file « Up next » |
| `W2GVoice.swift` | Moteur vocal : session audio, micro, connexions audio, volumes, détection de la parole |
| `W2GSwarm.swift` | Ensemble des connexions du salon : ouverture, fermeture, découpage des messages, blocage |
| `W2GTracker.swift` | Connexion à un tracker : annonces, offres, réponses, reconnexion |
| `W2GPeerLink.swift` | Une connexion WebRTC de données avec un membre ; serveurs STUN et TURN |
| `W2GModels.swift` | Types de données et conversion d'un titre entre l'iPhone et le format partagé |
| `W2GJSON.swift` | Lecture et écriture JSON compatibles avec JavaScript ; hexadécimal, hasard, minuteries |
| `W2GSync.swift` | Règles pures : écart, badges, élection, auto-sync, présence, invitations, textes |
| `W2GSyncV24.swift` | Règles du vocal et de la file |
| `W2GSyncV25.swift` | Validation des messages, limites, identité des membres, codes de salon |
| `W2GSyncV26.swift` | Comparaison des clés d'épisode, copies d'identité, limites de fréquence |
| `W2GSyncV28.swift` | Règles du partage de lien avec le site web |

### Discord

| Fichier | Rôle |
|---|---|
| `DiscordPresence.swift` | Liaison du compte, connexion, choix et envoi du statut, boutons |
| `DiscordSDK.swift` | Pont entre Swift et le SDK Discord (écrit en C) : appels, textes, mémoire, réponses |

### Raccordements hors de ces dossiers

| Fichier | Rôle |
|---|---|
| `UI/Shell/AppWiring.swift` | Relie le salon et Discord au lecteur et au compte actif |
| `UI/Shell/ShellPlayback.swift` | Démarre un titre reçu ; signale les actions et la fin d'épisode |
| `UI/Shell/ShellNavigation.swift` | Ouvre les liens de salon |
| `UI/Shell/ShellToasts.swift` | Affiche les invitations hors du lecteur |
| `UI/Shell/ShellPlayerSettingsView.swift`, `ShellSocialSettingsView.swift` | Réglages |
| `common/routes/w2g/PROTOCOL.md` | Référence du protocole, commune à toutes les versions |
| `ios-native/PARITY/watch-together.md` | Comparaison avec l'application de bureau |

---

## Données conservées

| Donnée | Où | Durée |
|---|---|---|
| Réglages Watch Together et Discord | Réglages de l'application (UserDefaults) | Permanente |
| Mot de passe du serveur TURN (`settings.w2gTurnCredential`) | Trousseau | Jusqu'à ce qu'il soit vidé |
| Jeton de renouvellement Discord (`discord.refreshToken`) | Trousseau | Jusqu'à Unlink ou refus par Discord |
| Salon, membres, chat (200 lignes), file, statuts | Mémoire seulement | Perdus en quittant le salon |
| Identifiant anonyme | Mémoire seulement | Jusqu'à la fermeture de l'application |

Le nom et le mot de passe TURN sont exclus de l'export des réglages. Le journal de l'application note l'activité du salon, y compris le titre partagé, mais pas le texte des messages.

## Services extérieurs

| Service | Usage |
|---|---|
| `tracker.openwebtorrent.com`, `tracker.webtorrent.dev`, `tracker.files.fm` | Mise en relation des membres |
| `stun.l.google.com`, `global.stun.twilio.com` | Recherche d'une connexion directe |
| Serveur TURN de l'utilisateur | Relais facultatif |
| Discord (SDK Social) | Compte et statut |
| AniList, MyAnimeList | Avatars et liens de profil |
| AniList, MyAnimeList, TMDB, page de Tsumi | Destination des boutons Discord |

Les connexions étant directes, les appareils d'un salon échangent leurs adresses réseau.

## Réglages

| Réglage | Clé | Défaut | Effet |
|---|---|---|---|
| Auto-Sync | `w2gAutoSync` | activé | Recalage automatique sur l'hôte |
| Watch on my own | `w2gWatchOnMyOwn` | désactivé | Ne pas suivre le salon |
| Display name | `w2gDisplayName` | vide | Nom affiché sans compte |
| Lower the Video While Someone Speaks | `w2gVoiceDucking` | activé | Vidéo à 30 % pendant la parole |
| Push-to-Talk | `w2gPushToTalk` | désactivé | Micro ouvert seulement bouton tenu |
| Share My Episode With the Website | `w2gRelay` | activé | Donner le lien aux membres du site |
| TURN Server | `w2gTurnUrl`, `w2gTurnUsername`, `w2gTurnCredential` | vide | Relais si la connexion directe échoue |
| Discord Rich Presence | `enableRPC` | `full` | Full, Limited ou Disabled |
| Second Discord Button | `rpcSecondButton` | `mal` | MyAnimeList ou Download Tsumi |
| Adult Content on Discord | `rpcHideAdult` | `title` | Masquer le titre, l'activité, ou rien |

Autorisations iOS : micro (vocal) et réseau local (membres sur le même Wi-Fi).

---

## Limites connues

- **Réseaux stricts** : sans serveur TURN, certaines connexions directes échouent, surtout en 4G ou 5G.
- **Arrière-plan** : iOS suspend l'application si la vidéo ou le vocal ne continue pas. Les connexions tombent alors et se refont au retour.
- **Salon sans hôte** : si on rejoint un code dont le créateur est absent, aucun hôte n'est désigné. La file n'est pas disponible et chacun contrôle la lecture.
- **Trackers publics** : si les trois sont en panne, personne ne peut entrer. Les membres déjà reliés le restent.
- **Vitesse de lecture** : elle est affichée mais pas synchronisée. Le badge indique « Different speed ».
- **Épisode suivant** : pour une série par saisons, « Add next episode » ajoute 1 au numéro sans vérifier la fin de la saison.
- **Compte** : l'identité est fixée à l'entrée. Changer de profil fait quitter puis rejoindre le même salon : un hôte seul y perd sa file.
- **Chat** : rien n'est enregistré, et un nouveau venu ne voit pas les anciens messages. L'écran du salon montre les 50 dernières lignes, le panneau du lecteur les 100 dernières.
- **Relais vidéo** : l'iPhone peut donner un lien au site, mais pas lui retransmettre sa vidéo comme le fait l'application de bureau.
- **Discord** : après un échec de connexion, l'application réessaie au retour au premier plan ou avec « Reconnect ». Elle n'a pas de relance régulière à elle.
- **Non vérifié sur appareil** : la documentation de parité signale que le vocal entre deux appareils, le comportement de la session audio et le partage de lien avec le site n'ont pas été testés en conditions réelles.

## Pour un développeur

- Les fichiers `W2GSync*.swift` ne contiennent ni interface ni réseau. Ils reprennent `sync.js` règle par règle : une modification doit être faite des deux côtés et dans `PROTOCOL.md`.
- Un membre est désigné par sa **clé** (`identifiant#session`), pas seulement par son compte. Le retrait d'un membre, lui, vise le compte.
- Tout ce qui vient d'un membre passe par `W2GSync.validateEvent` avant d'être utilisé.
- Une position venant du salon passe par `onApplyPlayer` ; elle ne doit jamais être renvoyée comme une action locale.
- Ne jamais rappeler le SDK Discord depuis l'une de ses réponses : `DiscordCallbacks.onMain` reporte le travail au tour suivant, car l'appel direct corrompt la mémoire.
- Le SDK Discord est propriétaire et absent du dépôt : la compilation automatique l'ajoute avant de générer le projet.
