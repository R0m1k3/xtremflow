# XtremFlow

Application IPTV web auto-hébergée. Un frontend Flutter Web et un serveur Rust natif tiennent dans une seule image Docker. XtremFlow se branche sur un abonnement Xtream Codes et y ajoute un magnétoscope (enregistrements planifiés, enregistrements récurrents), un guide TV avec repli XMLTV et le transcodage FFmpeg à la demande.

![Le Direct : liste des chaînes et panneau de la chaîne sélectionnée](docs/screenshots/direct-chaines.webp)

## Captures

Toutes les captures utilisent des données fictives.

| | |
|---|---|
| ![Direct, vue des groupes](docs/screenshots/direct-groupes.webp) | ![Barre latérale dépliée](docs/screenshots/barre-laterale.webp) |
| Direct : groupes favoris épinglés, puis tous les groupes | Barre latérale dépliée au survol |
| ![Films](docs/screenshots/films.webp) | ![Fiche d'une série](docs/screenshots/fiche-serie.webp) |
| Films : affiche à la une et catalogue | Fiche série : saisons et épisodes |
| ![Lecteur en direct](docs/screenshots/lecteur-direct.webp) | ![Lecteur d'un film](docs/screenshots/lecteur-film.webp) |
| Lecteur en direct, liste des chaînes ouverte (touche C) | Lecteur d'un film : barre de lecture, ±10 s, vitesse |
| ![Enregistrements](docs/screenshots/enregistrements.webp) | ![Réglages](docs/screenshots/reglages.webp) |
| Enregistrements en cours, planifiés, terminés | Réglages : filtres, streaming, lecture |
| ![Connexion](docs/screenshots/connexion.webp) | <img src="docs/screenshots/telephone-direct.webp" alt="Direct sur téléphone" width="260"> |
| Connexion | Sur téléphone (largeur < 768 px) |

## Fonctionnalités

- Direct, Films et Séries : catalogues Xtream avec catégories, recherche, favoris et reprise de lecture.
- Aperçu vidéo muet dans le Direct : en survolant une chaîne, son image apparaît dans le panneau de droite. L'aperçu utilise une connexion que l'ouverture suivante sur le même compte libère aussitôt, il marche donc aussi avec un abonnement limité à une connexion. Il se coupe en quittant la liste, en cachant l'onglet du navigateur ou après 3 min d'inactivité, et se désactive dans Réglages → Lecture.
- Guide TV : panneau de l'abonné en priorité, repli automatique sur un fichier XMLTV quand le panneau ne se met plus à jour.
- Enregistrements : planification depuis le guide, capture du flux brut en `.ts` avec reconnexion automatique, reprise dans le même fichier après un redémarrage du serveur, conversion en MKV à la fin.
- Saut des pubs dans Jellyfin : après chaque enregistrement, Comskip repère les coupures pub et les inscrit comme chapitres « Commercial » dans le MKV, plus un `.edl` lu par Kodi. Voir [Saut des pubs (Jellyfin)](#saut-des-pubs-jellyfin).
- Enregistrements récurrents : toutes les diffusions d'une émission sont enregistrées (le guide est relu toutes les 4 h).
- Transcodage à la demande : `source | high | medium | low`, en direct comme en VOD. `source` ne transcode rien. NVENC en option.
- Plusieurs utilisateurs : comptes locaux (bcrypt), playlists par utilisateur, panneau d'administration.
- Souris et clavier : un seul élément allumé à la fois, que le focus vienne du survol ou des flèches.

### Raccourcis du lecteur

| Touche | Direct | Film, série, enregistrement |
|---|---|---|
| Espace, K | Lecture / pause | Lecture / pause |
| ← / → | Chaîne précédente / suivante | −10 s / +10 s (Maj : −60 s / +60 s) |
| ↑ / ↓ | Chaîne suivante / précédente | |
| J / L | | −60 s / +60 s |
| 0 à 9 | | Aller à 0 %, 10 %… 90 % |
| , / . | | Ralentir / accélérer |
| C | Ouvrir la liste des chaînes (↑/↓, Entrée pour zapper, Échap pour fermer) | |
| M | Couper le son | Couper le son |
| F | Plein écran | Plein écran |

## Interface

Charte « Salle obscure », commune avec l'application sœur xtremobile : fond graphite, un seul accent bleu, rouge réservé à la progression du programme en cours et à l'enregistrement en cours. Police Figtree embarquée, aucune requête vers Google Fonts. Une barre latérale de 88 px se déplie à 240 px au survol ou quand le focus clavier y entre. Sous 768 px de large, les écrans téléphone prennent le relais avec une barre de navigation en bas.

Le détail (jetons, focus, composants, mouvement) est dans [`DESIGN_SYSTEM.md`](DESIGN_SYSTEM.md).

## Stack

| Couche | Techno |
|---|---|
| Frontend | Flutter Web (Riverpod, GoRouter), lecteurs HTML (hls.js et mpegts.js embarqués) |
| Backend | Rust (tokio, axum, reqwest/rustls, rusqlite), un seul binaire natif |
| Base | SQLite côté serveur (`/app/data/xtremflow.db`) |
| Capture et transcodage | FFmpeg (build BtbN, NVENC inclus) |
| Conteneur | Debian slim multi-stage, port 8089 |

## Démarrage rapide (Docker)

```bash
docker-compose up -d --build
# Application sur http://localhost:8089
```

Au premier démarrage, le serveur crée un compte `admin` avec un mot de passe aléatoire, affiché une seule fois dans les journaux (`docker logs xtremflow`), sauf si `ADMIN_INITIAL_PASSWORD` est défini. Changez-le après la première connexion.

L'image publiée est `ghcr.io/r0m1k3/xtremflow:latest`.

### Variables d'environnement (docker-compose.yml)

| Variable | Défaut | Rôle |
|---|---|---|
| `RECORDINGS_PATH` | `./data/recordings` | Dossier hôte des enregistrements |
| `PUID` / `PGID` | *(utilisateur interne)* | UID/GID du serveur, à aligner sur le propriétaire du dossier d'enregistrement (Unraid : `99` / `100`, comme Plex) |
| `UMASK` | `002` | Droits des fichiers créés (lisibles par tous, groupe en écriture) |
| `TZ` | `Europe/Paris` | Fuseau du conteneur (les enregistrements sont stockés en UTC) |
| `MAX_CONCURRENT_RECORDINGS` | `2` | Enregistrements simultanés |
| `EPG_XMLTV_URLS` | fichiers FR, CH, BE | Sources XMLTV de repli (vide : aucun appel sortant) |
| `ADMIN_INITIAL_PASSWORD` | *(généré)* | Mot de passe initial du compte admin |
| `MIN_FREE_DISK_MB` | `500` | Espace libre minimal pour démarrer ou reprendre une capture et à chaque reconnexion. Sous ce seuil, ou si le disque se remplit pendant l'écriture, l'enregistrement s'arrête (« Disque plein : enregistrement arrêté ») et le début déjà capturé est conservé en `.ts` |
| `MAX_STREAMS_PER_USER` | `4` | FFmpeg de lecture simultanés (HLS, aperçus et `turbo.ts` compris) par utilisateur. Au-delà, le plus ancien est fermé pour faire place au nouveau. `0` : sans limite. Les captures des enregistrements ne comptent pas |
| `HLS_TMP_MAX_MB` | `4096` | Taille maximale du dossier HLS temporaire (`xtremflow_streams` dans le dossier temporaire du conteneur). Au-delà, les sessions inactives depuis plus de 30 s sont fermées, les plus anciennes d'abord. `0` : sans limite |
| `XMLTV_MAX_MB` | `200` | Taille maximale d'un guide XMLTV, téléchargé puis décompressé. Au-delà, la source est abandonnée (message dans le journal) sans affecter le reste du serveur |
| `RECORDINGS_QUOTA_GB` | `0` (désactivé) | Quota du dossier d'enregistrements (les plus anciens enregistrements terminés partent en premier) |
| `COMMERCIAL_DETECTION` | `true` | Repérage des pubs des enregistrements terminés (Comskip) ; `false` pour le couper |
| `COMSKIP_INI` | *(réglages intégrés)* | Chemin d'un `comskip.ini` personnalisé (monté dans le conteneur) pour ajuster la détection |
| `COMSKIP_PATH` | `/usr/local/bin/comskip` | Binaire Comskip (hors Docker, ex. `comskip.exe` sous Windows) |
| `TRUSTED_PROXIES` | *(vide : aucun)* | IP ou plages CIDR (ex. `172.18.0.0/16`) des reverse proxies dont l'en-tête `X-Forwarded-For` est pris en compte, lu de droite à gauche. Vide : le serveur retient l'IP de la connexion |
| `PROXY_ALLOW_PRIVATE_HOSTS` | *(vide)* | Noms d'hôtes ou adresses IP du réseau local, séparés par des virgules, que le serveur peut joindre malgré la protection anti-SSRF (panneau IPTV local) |
| `CORS_ALLOW_LOCALHOST` | *(vide)* | `1` : accepte les origines `localhost` (développement du front sur un autre port). À laisser vide en production |

### Santé et arrêt

- `GET /api/health` (sans connexion) renvoie `{"status":"ok","db":true,"ffmpeg":true,"scheduler":true}` avec le code 200, ou `"status":"degraded"` avec le code 503 si la base, le binaire FFmpeg ou la boucle du planificateur d'enregistrements ne répond plus. Aucune autre information n'y figure.
- Le `HEALTHCHECK` de l'image appelle `/app/server --healthcheck --port 8089`, une sous-commande du serveur qui interroge cette route sur `127.0.0.1` (ni curl ni wget requis ; code de sortie 0 si la réponse est 200). À adapter si le serveur écoute sur un autre `--port`.
- À l'arrêt (`docker stop`, SIGTERM), le serveur clôt les enregistrements, envoie SIGTERM à tous ses FFmpeg (SIGKILL si l'un d'eux vit encore après 5 s) et attend leur fin réelle, 20 s au plus. Les fichiers compose fixent `stop_grace_period: 30s` pour lui laisser ce temps ; sans cela Docker coupe à 10 s.

### Reverse proxy et réseau local

- Derrière un reverse proxy (Nginx, Traefik, Caddy…), définissez `TRUSTED_PROXIES` avec l'IP ou le réseau Docker du proxy. Sans cela, tous les clients partagent l'IP du proxy pour la limite de requêtes (600 par minute) et la limite de tentatives de connexion (10 par minute).
- L'adresse du serveur IPTV d'une playlist, le proxy `/api/xtream/<url>` et les adresses de flux des enregistrements refusent toute adresse privée, loopback, link-local (métadonnées cloud), CGNAT ou réservée, y compris quand un nom de domaine y mène (contrôle au moment de la connexion). Un panneau IPTV hébergé sur le réseau local doit donc figurer dans `PROXY_ALLOW_PRIVATE_HOSTS`.

### Saut des pubs (Jellyfin)

Une fois un enregistrement terminé, le serveur lance Comskip (une analyse à la fois, en priorité basse ; compter un quart d'heure environ pour un match en HD). Le fichier reste lisible pendant l'analyse, puis est remplacé par une copie identique portant des chapitres `Programme` / `Commercial`. Un fichier `X.edl` (format Kodi) est déposé à côté ; son absence signale un enregistrement à analyser, repris au démarrage suivant du serveur (y compris les enregistrements antérieurs à cette fonction).

Côté Jellyfin (10.10 ou plus récent) :

1. Installer le plugin officiel **Chapter Segments Provider** (Tableau de bord → Plugins → Catalogue), puis redémarrer Jellyfin.
2. Dans les réglages du plugin, vérifier que le motif du type **Commercial** reconnaît le titre de chapitre `Commercial` (sinon y mettre `Commercial`), puis lancer la tâche planifiée **Media Segment Scan**.
3. Dans le client web, Paramètres → Lecture, section des segments de média : pour les publicités, choisir de demander à passer (bouton) ou de passer automatiquement. Les autres clients suivent selon leur version.
4. Avec la surveillance en temps réel de la bibliothèque, Jellyfin relit le fichier quand ses chapitres sont ajoutés ; sinon, « Actualiser les métadonnées » sur l'enregistrement.

La détection n'est pas infaillible (Comskip s'appuie surtout sur la disparition du logo de la chaîne, les images noires et les silences) : le saut reste proposé, jamais imposé, et le fichier n'est jamais coupé. Plex lit les chapitres mais n'en fait pas un bouton « Passer la pub ».

## Développement local

```bash
# Frontend (Flutter 3.47)
flutter pub get
flutter analyze && flutter test
node --test "test/web/*_test.mjs"   # tests du lecteur JS
flutter run -d chrome               # nécessite le backend pour les routes /api

# Backend (Rust ≥ 1.98)
cd server
cargo test
cargo clippy -- -D warnings
XTREMFLOW_DB_PATH=./dev.db cargo run -- --port 8089 --path ../build/web
```

`XTREMFLOW_DB_PATH` (défaut `/app/data/xtremflow.db`) et `RECORDINGS_DIR` (défaut `/app/recordings`) permettent de lancer le serveur hors conteneur. La base SQLite est compatible avec celle de l'ancien serveur Dart : schéma, migrations et formats de date sont identiques, une base existante est reprise telle quelle.

## Structure du projet

```
server/                 Serveur Rust (crate xtremflow-server)
└── src/
    ├── main.rs         Démarrage, arrêt propre (SIGTERM : clôture des enregistrements)
    ├── server.rs       Middlewares (journaux masqués, sécurité, rate limit, CORS) et routage
    ├── api/            Handlers HTTP (auth, playlists, enregistrements, EPG, proxy, streaming…)
    ├── services/       Planificateur d'enregistrements, sessions FFmpeg, XMLTV, logos
    ├── db.rs           SQLite (schéma, migrations)
    └── util/           Masquage des identifiants, chemins sûrs, mots de passe, ffprobe

lib/                    Frontend Flutter
├── core/               Modèles, thème, widgets partagés, router, clients API
├── features/           auth / admin / iptv (ordinateur)
└── mobile/             Écrans téléphone

web/                    Lecteurs HTML + bibliothèques embarquées (hls.js, mpegts.js)
docs/screenshots/       Captures de ce README
```

## Sécurité

- Mots de passe en bcrypt (les anciens hashes sont convertis à la connexion suivante).
- Les identifiants Xtream ne quittent jamais le serveur : la passerelle `/api/xtream-api` et le proxy `/api/xtream` (réservé aux sessions ouvertes) les ajoutent côté serveur.
- Identifiants masqués dans tous les journaux. Protection anti-SSRF, redirections comprises.
- Cookie de session HttpOnly, limite globale de requêtes et limite de tentatives de connexion par IP.

## CI et publication

`ci.yml` (analyse, tests Flutter, JS et Rust, build web et backend) tourne sur chaque PR et chaque push sur main. `docker-publish.yml` publie `ghcr.io/r0m1k3/xtremflow:latest` seulement après une CI verte sur main.

## Dépannage

- Journaux : `docker logs xtremflow` (les URL y sont masquées).
- Mot de passe admin perdu : supprimer le volume `xtremflow-data` recrée la base et affiche un nouveau mot de passe. Attention, cela efface aussi les utilisateurs et l'historique des enregistrements.
- Guide TV vide : vérifier `EPG_XMLTV_URLS` et que la chaîne a un `epg_channel_id`. L'en-tête `X-Epg-Source` des réponses `/api/epg/<id>` indique la source utilisée.
- Enregistrement échoué : bouton « Logs » sur la ligne de l'enregistrement ; la raison (`error_reason`) s'affiche sous le titre.
- Aperçu du Direct qui ne démarre pas : après un échec, il reste coupé 60 s (logo et programme seulement). Vérifier aussi le réglage « Aperçu vidéo dans le Direct ».

## Licence

Propriétaire, usage privé uniquement.
