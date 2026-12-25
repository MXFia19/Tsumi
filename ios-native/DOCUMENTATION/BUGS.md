# Bugs trouvés à la relecture du code

Trouvés en lisant le code, décembre 2026. Les corrections compilent, mais n'ont pas été essayées sur un appareil.

## Corrigés sur iPhone

**Listes et comptes**

- Une session AniList expirée vidait la liste affichée.
- La progression pouvait reculer si un autre appareil était plus avancé.
- La liste ne se mettait pas à jour au retour dans l'app.
- Une modification pouvait partir vers le mauvais profil lors d'un changement de profil, ou être effacée par une fiche en cours de chargement.
- MyAnimeList : jeton renouvelé deux fois (déconnexion possible) ; plantage si la liste contenait un doublon.
- Trakt, Simkl, MDBList : restes de l'ancien compte après une déconnexion.
- Position de lecture notée comme envoyée alors que l'envoi avait échoué.

**Téléchargements**

- Un épisode HLS incomplet pouvait être marqué « terminé » après un plantage.
- Une liste de téléchargements abîmée faisait supprimer les vidéos au lancement suivant.
- L'écran pouvait se verrouiller et couper les téléchargements après une lecture.
- Un paquet HLS supprimé par iOS donnait une erreur de lecture au lieu d'un retour au streaming.

**Lecteur**

- Passer le générique de fin ne comptait pas l'épisode comme vu.
- Une vidéo sans durée connue était comptée comme vue dès la première seconde.
- La piste de sous-titres changeait de langue en changeant de serveur ; l'ancienne ligne restait affichée.
- Une fenêtre pouvait s'ouvrir seule après avoir fermé le lecteur pendant un chargement.
- L'épisode suivant pouvait ne pas démarrer téléphone verrouillé.
- « External Player » était proposé pour un épisode téléchargé, sans pouvoir marcher.

**Écrans et notifications**

- L'export des réglages contenait les adresses des extensions (parfois une clé personnelle) : l'app demande maintenant quoi inclure.
- Rangées de l'accueil gardant d'anciens titres ; calendrier et recherche jamais rechargés ; « tirer pour rafraîchir » sans effet dans l'onglet Anime.
- Images refusées une fois et jamais redemandées ; mémoire des images mal comptée.
- Annonces perdues quand AniList ne répondait pas.
- Films annoncés sans date jamais complétés ensuite.
- Titres et marques « filler » absents 10 minutes après avoir quitté une fiche trop vite.
- Recherche par adresse d'image refusée si l'adresse contenait « & ».
- « Show My Anime » avec « Dubbed Audio » montrait aussi les titres non doublés.
- Year in Review en erreur quand la session AniList était expirée.
- Requêtes annulées tournant en boucle (batterie) ; plantage en tapant « nan » dans un réglage.

**Watch Together et Discord**

- L'épisode suivant démarrait seul après la fermeture du lecteur.
- Messages perdus après un passage du Wi-Fi à la 4G ; connexions inutiles gardées ouvertes.
- Un membre coupé restait muet au retour dans le salon ; ancien nom gardé après un changement de compte.
- Messages mal attribués quand le même compte est sur deux appareils ; position fausse après un chargement long.
- Discord bloqué sur « Reconnect » ; durée fausse pour le contenu adulte.

## Corrigés sur PC et dans le code partagé

- Rangées « Recent Subs » et « Recent Dubs » jamais rafraîchies, et leur filtre de format ignoré.
- Une panne de MyAnimeList était prise pour une session expirée.
- Titres d'épisodes de Kitsu et de MyAnimeList mélangés.
- « Show My Anime » faux avec un compte MyAnimeList.
- Un calendrier non téléchargé était noté comme à jour.
- Bannière d'un autre anime ou d'un autre film ; surveillance des pannes bloquée.
- Reprendre un téléchargement juste après la pause était ignoré.

## Restent à corriger (PC)

| Problème | Pourquoi il n'est pas encore corrigé |
|---|---|
| « Western - Recent TV Episodes » peut ouvrir l'épisode de la saison 1 | Il faut calculer le numéro absolu de l'épisode, à essayer dans l'app |
| Deux renouvellements MyAnimeList simultanés peuvent bloquer les requêtes | Demande de réorganiser la file de requêtes |
| Un réglage changé juste avant de quitter peut être perdu | Touche à la fermeture de l'app |
| Une fermeture pendant la première connexion peut perdre les réglages | Touche à la base de données locale : risqué sans essai |

Sur iPhone, rien de connu n'est laissé de côté dans cette liste, mais une relecture ne trouve pas tout. Les limites normales sont à la fin de chaque document.
