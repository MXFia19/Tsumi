# Documentation de Tsumi

Cette documentation explique, en français, tout ce que fait Tsumi et comment le code est rangé. Elle a été écrite en relisant le code en décembre 2026. Rien n'a été testé sur un iPhone pendant cette relecture.

| Document | Contenu |
|---|---|
| [01 - Cœur, comptes et listes](01-core-services.md) | Démarrage, AniList, MyAnimeList, Trakt, Simkl, MDBList, progression, réglages, journal |
| [02 - Catalogue et bibliothèque](02-catalog-library.md) | Accueil, recherche, calendrier, My Lists, suggestions, notifications, widgets |
| [03 - Lecteur](03-player.md) | Lecture, reprise, chapitres, son, sous-titres, image dans l'image |
| [04 - Téléchargements et extensions](04-downloads-extensions.md) | Sources vidéo, extensions de secours, test, téléchargements hors ligne |
| [05 - Interface](05-ui.md) | Tous les écrans et les réglages |
| [06 - Watch Together et Discord](06-watch-together.md) | Regarder à plusieurs, vocal, statut Discord |
| [07 - PC, site web et TV](07-desktop-web.md) | Application PC, site, TV LG, fabrication des versions |
| [Bugs](BUGS.md) | Bugs trouvés à la relecture : corrigés et restants |
| [Idées](IDEES.md) | Fonctions qui pourraient être ajoutées |

## L'essentiel en une minute

1. Tsumi ne contient aucune vidéo : ce sont les **extensions** ajoutées par l'utilisateur qui en donnent les liens.
2. Les **anime** viennent d'AniList, et la liste est celle du compte AniList ou MyAnimeList. Les **films et séries** viennent de TMDB, et leur liste (My Lists) est gardée sur l'appareil.
3. Appuyer sur Play lance l'épisode téléchargé s'il existe, sinon l'extension par défaut, puis les extensions de secours, puis la liste des résultats.
4. Quand assez d'un épisode est vu (85 % par défaut), la liste est mise à jour. Hors ligne, la mise à jour attend.

## Quand quelque chose ne marche pas

1. **Settings > Extensions > Test Extensions** : dit quelle extension ne marche plus et pourquoi.
2. **Settings > App > Logs** : le journal de l'app, à enregistrer dans Fichiers ou à copier. Il ne contient ni mot de passe ni jeton.
3. Une extension marquée « address missing » doit être ajoutée de nouveau avec son adresse.
4. « Downloads wait for Wi-Fi » : l'iPhone est en données mobiles. Toucher « Use Mobile Data This Time » ou couper « Wi-Fi Only ».

## Pour un développeur

- L'app iPhone est dans `ios-native/` (SwiftUI, projet créé par XcodeGen à partir de `ios-native/project.yml`).
- L'app PC est dans `electron/` et partage son code avec le site et la TV dans `common/`.
- `ios-native/PARITY/` compare, fonction par fonction, l'iPhone et le PC (en anglais).
- L'IPA est fabriqué par le workflow `.github/workflows/ios-native.yml`.
